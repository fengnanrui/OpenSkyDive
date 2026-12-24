package app.openskydive.agent;

import android.graphics.Rect;
import android.os.Bundle;
import android.os.SystemClock;
import android.text.InputType;
import android.view.accessibility.AccessibilityNodeInfo;
import java.util.*;
import static android.view.accessibility.AccessibilityNodeInfo.*;

final class Screen {
    static final class Item {
        final int id;
        final String name,role,value;
        final List<String> ops=new ArrayList<>();
        final AccessibilityNodeInfo node;
        final Rect bounds=new Rect();
        final boolean edit;
        Item(int index,String title,String kind,String current,AccessibilityNodeInfo source,String... actions) {
            id=index; name=title;role=kind;value=current;node=source;
            ops.add("read");ops.addAll(Arrays.asList(actions));
            edit=ops.contains("replace");
            if(node!=null)node.getBoundsInScreen(bounds);
        }
        boolean same(Item i) {
            return id==i.id && Objects.equals(node,i.node) && name.equals(i.name) && role.equals(i.role) &&
                value.equals(i.value) && ops.equals(i.ops) && bounds.equals(i.bounds);
        }
    }
    final ArrayList<Item> items=new ArrayList<>();
    final String app;
    final int window;
    private int remaining=240;
    private final long deadline=SystemClock.uptimeMillis()+3500;
    Screen(String pkg,int id) {app=pkg;window=id;}
    boolean same(Screen other) {
        if(!app.equals(other.app) || window!=other.window || items.size()!=other.items.size())return false;
        for(int i=0;i<items.size();i++) if(!items.get(i).same(other.items.get(i)))return false;
        return true;
    }
    static String str(CharSequence s){return s==null?"":s.toString().trim();}
    static boolean secure(AccessibilityNodeInfo n) {
        int variation=n.getInputType() & InputType.TYPE_MASK_VARIATION;
        return n.isPassword() || variation==InputType.TYPE_TEXT_VARIATION_PASSWORD ||
            variation==InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD || variation==InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
            (variation==InputType.TYPE_NUMBER_VARIATION_PASSWORD &&
              (n.getInputType()&InputType.TYPE_MASK_CLASS)==InputType.TYPE_CLASS_NUMBER);
    }
    static Screen capture(AccessibilityNodeInfo root,String expected,int window) throws Exception {
        if(root==null || !expected.equals(str(root.getPackageName())) || window!=root.getWindowId())
            throw new Exception("已切换应用或窗口。");
        Screen s=new Screen(expected,window);
        s.walk(root,0);
        if(s.items.isEmpty())throw new Exception("没有可读取的具名控件。");
        return s;
    }
    private void walk(AccessibilityNodeInfo n,int depth) throws Exception {
        if(n==null || --remaining<0 || depth>18 || items.size()>=60)return;
        if(SystemClock.uptimeMillis()>deadline)throw new Exception("读取窗口超时。");
        if(n.getWindowId()!=window || !app.equals(str(n.getPackageName())) || secure(n))return;
        String name=str(n.getContentDescription()),hint=str(n.getHintText());
        if(Plan.sensitive(name) || Plan.sensitive(hint))return;
        if(n.isVisibleToUser() && n.isEnabled()) {
            boolean editable=n.isEditable();
            if(name.isEmpty())name=editable ? hint : str(n.getText());
            if(name.isEmpty() && n.isScrollable())name="Scroll";
            if(name.isEmpty() && editable)name="Input";
            if(!name.isEmpty() && name.length()<=100 && !Plan.sensitive(name)) {
                String current=editable && !n.isShowingHintText() && n.getText()!=null ? n.getText().toString():"";
                    if(current.length()<=200 && !Plan.sensitive(current) && (current.isEmpty() || !name.contains(current))) {
                    ArrayList<String> ops=new ArrayList<>();
                    List<AccessibilityAction> actions=n.getActionList();
                    if(editable && actions.contains(AccessibilityAction.ACTION_SET_TEXT))ops.add("replace");
                    if(!editable && n.isClickable() && actions.contains(AccessibilityAction.ACTION_CLICK))ops.add("press");
                    if(n.isScrollable() && actions.contains(AccessibilityAction.ACTION_SCROLL_FORWARD))ops.add("scrollDown");
                    if(n.isScrollable() && actions.contains(AccessibilityAction.ACTION_SCROLL_BACKWARD))ops.add("scrollUp");
                    items.add(new Item(items.size()+1,name,str(n.getClassName()),current,n,ops.toArray(new String[0])));
                }
            }
        }
        for(int i=0;i<n.getChildCount() && remaining>0 && items.size()<60;i++)walk(n.getChild(i),depth+1);
    }
    void dispatch(Plan.Step step) throws Exception {
        Item fresh=items.get(step.item.id-1);
        if(!fresh.same(step.item) || !fresh.ops.contains(step.op) || fresh.node==null || secure(fresh.node))
            throw new Exception("控件已变化。");
        int action;
        Bundle args=new Bundle();
        switch(step.op) {
            case "press": action=ACTION_CLICK;break;
            case "scrollDown": action=ACTION_SCROLL_FORWARD;break;
            case "scrollUp": action=ACTION_SCROLL_BACKWARD;break;
            case "replace": action=ACTION_SET_TEXT;args.putCharSequence(ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,step.text);break;
            default:throw new Exception("操作不受支持。");
        }
        if(!fresh.node.performAction(action,args))throw new Exception("应用拒绝了操作。");
    }
}

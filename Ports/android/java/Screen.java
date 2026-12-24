package app.openskydive.agent;

import android.graphics.Rect;
import android.os.Bundle;
import android.os.SystemClock;
import android.text.InputType;
import android.view.accessibility.AccessibilityNodeInfo;
import android.net.Uri;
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
        boolean navigation,timerDigit;
        Item(int index,String title,String kind,String current,AccessibilityNodeInfo source,String... actions) {
            id=index; name=title;role=kind;value=current;node=source;
            ops.add("read");ops.addAll(Arrays.asList(actions));
            edit=ops.contains("replace");
            if(node!=null)node.getBoundsInScreen(bounds);
        }
        boolean same(Item i) {
            return id==i.id && Objects.equals(node,i.node) && name.equals(i.name) && role.equals(i.role) &&
                value.equals(i.value) && ops.equals(i.ops) && bounds.equals(i.bounds) && navigation==i.navigation && timerDigit==i.timerDigit;
        }
    }
    final ArrayList<Item> items=new ArrayList<>();
    final Rect area=new Rect();
    final String app;
    final int window;
    String origin="",document="";
    boolean protectedContent;
    private int remaining=720;
    private final long deadline=SystemClock.uptimeMillis()+3500;
    Screen(String pkg,int id) {app=pkg;window=id;}
    String timerReading(){
        for(Item item:items)if(item.node!=null && (app+":id/timer_setup_time").equals(item.node.getViewIdResourceName()))
            return item.name;
        return "";
    }
    static boolean setupDigit(String id,String label,String role){
        return label.matches("[0-9]") && role.equals("android.widget.Button") &&
            ("com.android.deskclock:id/timer_setup_digit_"+label).equals(id);
    }
    // A digit only changes an unstarted timer draft. Never classify start,
    // delete, an arbitrary keypad or a user-installed lookalike as safe.
    void classifyTimer(android.content.pm.PackageManager pm){
        if(!app.equals("com.android.deskclock") || !origin.isEmpty() || protectedContent || timerReading().isEmpty())return;
        try{
            android.content.pm.ApplicationInfo info=pm.getApplicationInfo(app,0);
            if((info.flags&android.content.pm.ApplicationInfo.FLAG_SYSTEM)==0)return;
        }catch(android.content.pm.PackageManager.NameNotFoundException denied){return;}
        for(Item item:items)if(item.node!=null && item.ops.contains("press"))
            item.timerDigit=setupDigit(item.node.getViewIdResourceName(),item.name,item.role);
    }
    boolean webTitleOnly() {
        if(origin.isEmpty())return false;
        for(int i=0;i<items.size();i++)
            if("android.webkit.WebView".equals(items.get(i).role))return i==items.size()-1;
        return false;
    }
    boolean same(Screen other) {
        if(!area.equals(other.area) || !app.equals(other.app) || window!=other.window || !document.equals(other.document) ||
            protectedContent!=other.protectedContent || items.size()!=other.items.size())return false;
        for(int i=0;i<items.size();i++) if(!items.get(i).same(other.items.get(i)))return false;
        return true;
    }
    boolean allowsUnchangedTab(Screen previous,Plan.Step step) {
        // Clock ticks and updated badges elsewhere are irrelevant to selecting
        // a stable native tab. Never relax freshness for other actions.
        if(!"press".equals(step.op) || !step.item.navigation || !origin.isEmpty() ||
            !document.isEmpty() || !previous.document.isEmpty() || !app.equals(previous.app) ||
            window!=previous.window || protectedContent || previous.protectedContent ||
            !area.equals(previous.area) || step.item.id<1 || step.item.id>items.size())return false;
        return items.get(step.item.id-1).same(step.item);
    }
    static String str(CharSequence s){return s==null?"":s.toString().trim();}
    private static String label(CharSequence s){return str(s).replaceAll("[\\r\\n\\t]+"," ");}
    static boolean secure(AccessibilityNodeInfo n) {
        int variation=n.getInputType() & InputType.TYPE_MASK_VARIATION;
        return n.isPassword() || variation==InputType.TYPE_TEXT_VARIATION_PASSWORD ||
            variation==InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD || variation==InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
            (variation==InputType.TYPE_NUMBER_VARIATION_PASSWORD &&
              (n.getInputType()&InputType.TYPE_MASK_CLASS)==InputType.TYPE_CLASS_NUMBER);
    }
    static Screen capture(AccessibilityNodeInfo root,String expected,int window) throws Exception {
        return capture(root,expected,window,false);
    }
    // Legacy tab strips sometimes publish each tab as a clickable layout.
    // Require a native tab container and exactly one selected peer.
    private boolean nativeTab(AccessibilityNodeInfo n) {
        if(!n.isClickable() || n.isCheckable() || n.isEditable() || !document.isEmpty())return false;
        String role=str(n.getClassName());
        if(role.equals("android.app.ActionBar$Tab"))return true;
        if(!role.equals("android.widget.LinearLayout") || n.isSelected())return false;
        AccessibilityNodeInfo row=n.getParent();
        if(row==null)return false;
        // Accessibility services may flatten the non-interactive inner row.
        AccessibilityNodeInfo strip=str(row.getClassName()).equals("android.widget.HorizontalScrollView")?row:row.getParent();
        if(strip==null || !str(strip.getClassName()).equals("android.widget.HorizontalScrollView") ||
            !str(strip.getViewIdResourceName()).equals(app+":id/tabs") ||
            row.getChildCount()<2 || row.getChildCount()>12)return false;
        int selected=0;
        for(int i=0;i<row.getChildCount();i++){
            AccessibilityNodeInfo peer=row.getChild(i);
            if(peer==null || (!peer.isSelected() && !peer.isClickable()) || peer.isCheckable() ||
                !role.equals(str(peer.getClassName())))return false;
            if(peer.isSelected())selected++;
        }
        return selected==1;
    }
    static Screen capture(AccessibilityNodeInfo root,String expected,int window,boolean visual) throws Exception {
        if(root==null || !expected.equals(str(root.getPackageName())) || window!=root.getWindowId())
            throw new Exception("已切换应用或窗口。");
        Screen s=new Screen(expected,window);root.getBoundsInScreen(s.area);
        s.walk(root,0);
        if(s.items.isEmpty() && !(visual && !s.protectedContent))throw new Exception("没有可读取的具名控件。");
        return s;
    }
    private void walk(AccessibilityNodeInfo n,int depth) throws Exception {
        if(n==null || --remaining<0 || depth>18 || items.size()>=60)return;
        if(SystemClock.uptimeMillis()>deadline)throw new Exception("读取窗口超时。");
        if(n.getWindowId()!=window || !app.equals(str(n.getPackageName())))return;
        if(secure(n)){protectedContent=true;return;}
        String name=label(n.getContentDescription()),hint=label(n.getHintText());
        if(Plan.sensitive(name) || Plan.sensitive(hint)){protectedContent=true;return;}
        Rect bounds=new Rect();n.getBoundsInScreen(bounds);
        String resource=str(n.getViewIdResourceName());
        if(n.isEditable() && resource.matches(".*:id/(url_bar|url_field|search_box_text|mozac_browser_toolbar_url_view)")) {
            document=str(n.getText());
            Uri uri=Uri.parse(document);
            if("https".equals(uri.getScheme()) && uri.getHost()!=null && uri.getUserInfo()==null)
                origin=uri.getEncodedAuthority();
            return;
        }
        if(n.isVisibleToUser() && n.isEnabled() && !bounds.isEmpty()) {
            boolean editable=n.isEditable();
            if(name.isEmpty())name=editable ? hint : label(n.getText());
            if(name.isEmpty() && n.isScrollable())name="Scroll";
            if(name.isEmpty() && editable)name="Input";
            if(Plan.sensitive(name))protectedContent=true;
            if(!name.isEmpty() && name.length()<=600 && !Plan.sensitive(name)) {
                String current=editable && !n.isShowingHintText() && n.getText()!=null ? n.getText().toString():"";
                    if(current.length()<=200 && !Plan.sensitive(current) && (current.isEmpty() || !name.contains(current))) {
                    ArrayList<String> ops=new ArrayList<>();
                    List<AccessibilityAction> actions=n.getActionList();
                    if(editable && actions.contains(AccessibilityAction.ACTION_SET_TEXT))ops.add("replace");
                    if(!editable && n.isClickable() && actions.contains(AccessibilityAction.ACTION_CLICK))ops.add("press");
                    if(n.isScrollable() && actions.contains(AccessibilityAction.ACTION_SCROLL_FORWARD))ops.add("scrollDown");
                    if(n.isScrollable() && actions.contains(AccessibilityAction.ACTION_SCROLL_BACKWARD))ops.add("scrollUp");
                    Item item=new Item(items.size()+1,name,str(n.getClassName()),current,n,ops.toArray(new String[0]));
                    item.navigation=nativeTab(n);
                    items.add(item);
                } else {
                    protectedContent=true;
                }
            }
        }
        // Chromium projects offscreen rows to a zero-height rectangle. They
        // must not use up the traversal budget before the visible section.
        if(depth>0 && !origin.isEmpty() && bounds.isEmpty())return;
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
    // Some WebViews acknowledge ACTION_CLICK without ever navigating. Choose
    // exactly one route before dispatch; never retry an uncertain press.
    android.graphics.Point webTap(Plan.Step step) throws Exception {
        if(origin.isEmpty() || !"press".equals(step.op) || !"android.view.View".equals(step.item.role))return null;
        Item fresh=items.get(step.item.id-1);
        Rect box=fresh.bounds;
        if(!fresh.same(step.item) || !fresh.ops.contains("press") || secure(fresh.node) ||
            box.width()<10 || box.height()<10 || !area.contains(box))throw new Exception("网页链接没有完整显示。");
        return new android.graphics.Point(box.centerX(),box.centerY());
    }
}

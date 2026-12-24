package app.openskydive.agent;

import android.accessibilityservice.*;
import android.graphics.*;
import android.hardware.HardwareBuffer;
import android.os.Build;
import android.util.Base64;
import java.io.ByteArrayOutputStream;
import java.util.function.Consumer;

final class Frame {
    final Bitmap bitmap;
    final String jpeg;
    final Rect area;
    private Frame(Bitmap image,Rect bounds) {
        area=new Rect(bounds);
        float scale=Math.min(1f,1152f/Math.max(image.getWidth(),image.getHeight()));
        bitmap=Bitmap.createScaledBitmap(image,Math.max(1,Math.round(image.getWidth()*scale)),Math.max(1,Math.round(image.getHeight()*scale)),true);
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();
        if(!bitmap.compress(Bitmap.CompressFormat.JPEG,83,bytes))throw new IllegalStateException();
        jpeg=Base64.encodeToString(bytes.toByteArray(),Base64.NO_WRAP);
    }
    static void capture(Access service,Screen view,Consumer<Frame> callback) {
        if(Build.VERSION.SDK_INT<34 || view.protectedContent || view.area.isEmpty()) {callback.accept(null);return;}
        service.takeScreenshotOfWindow(view.window,service.getMainExecutor(),new AccessibilityService.TakeScreenshotCallback(){
            public void onFailure(int error){callback.accept(null);}
            public void onSuccess(AccessibilityService.ScreenshotResult result){
                Frame frame=null;
                try(HardwareBuffer source=result.getHardwareBuffer()){
                    Bitmap raw=Bitmap.wrapHardwareBuffer(source,result.getColorSpace());
                    if(raw!=null){
                        frame=new Frame(raw.copy(Bitmap.Config.ARGB_8888,false),view.area);raw.recycle();
                    }
                }catch(RuntimeException ignored){}
                callback.accept(frame);
            }
        });
    }
    Bitmap annotated(int[] path) {
        if(path==null)return bitmap;
        Bitmap copy=bitmap.copy(Bitmap.Config.ARGB_8888,true);
        Paint pen=new Paint(Paint.ANTI_ALIAS_FLAG);pen.setColor(0xffff552b);pen.setStrokeWidth(6);pen.setStyle(Paint.Style.STROKE);
        Canvas canvas=new Canvas(copy);
        Path preview=path(path,new Rect(0,0,bitmap.getWidth(),bitmap.getHeight()));
        canvas.drawPath(preview,pen);
        canvas.drawCircle(path[0]*bitmap.getWidth()/1000f,path[1]*bitmap.getHeight()/1000f,18,pen);
        return copy;
    }
    private static Path path(int[] p,Rect b) {
        Path path=new Path();
        for(int i=0;i<p.length;i+=2){
            float x=b.left+p[i]*(b.width()-1)/1000f, y=b.top+p[i+1]*(b.height()-1)/1000f;
            if(i==0)path.moveTo(x,y);else path.lineTo(x,y);
        }
        return path;
    }
    void dispatch(Access service,int[] points,Rect overlay) throws Exception {
        if(Math.abs((double)area.width()/area.height()-(double)bitmap.getWidth()/bitmap.getHeight())>.03)
            throw new Exception("图像比例和窗口不同，手势已取消。");
        Path line=path(points,area);
        RectF cover=new RectF();line.computeBounds(cover,true);cover.inset(-6,-6);
        if(RectF.intersects(cover,new RectF(overlay)))throw new Exception("请将浮条移开后重试。");
        long duration=points.length==2?65:Math.min(1250,350+points.length*8);
        GestureDescription gesture=new GestureDescription.Builder().addStroke(new GestureDescription.StrokeDescription(line,0,duration)).build();
        if(!service.dispatchGesture(gesture,null,null))throw new Exception("系统拒绝了手势。");
    }
}

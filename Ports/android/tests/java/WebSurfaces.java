package app.openskydive.agent;

import android.app.*;
import android.content.Intent;
import android.graphics.*;
import android.os.*;
import android.webkit.*;
import android.view.*;
import java.io.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import org.json.*;

// Real Chromium frame isolation and compositor. The two test origins are
// fulfilled locally. No microphone, network, app data or profile is required.
final class WebSurfaces {
    private final Instrumentation test;
    private final Activity owner;
    private WebView web;
    private final String script;
    WebSurfaces(Instrumentation test)throws Exception{
        this.test=test;
        script=Plan.read(test.getTargetContext().getAssets().open("region.js"));
        owner=test.startActivitySync(new Intent(test.getTargetContext(),Main.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    }
    private String js(String code)throws Exception{
        CompletableFuture<String> result=new CompletableFuture<>();
        test.runOnMainSync(()->web.evaluateJavascript(code,result::complete));
        return result.get(5,TimeUnit.SECONDS);
    }
    private void require(boolean ok,String name)throws Exception{if(!ok)throw new Exception(name);}
    void run()throws Exception{
        CountDownLatch ready=new CountDownLatch(1);
        test.runOnMainSync(()->{
            owner.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
            web=new WebView(owner);owner.setContentView(web);
            web.getSettings().setJavaScriptEnabled(true);
            web.setWebViewClient(new WebViewClient(){
                public WebResourceResponse shouldInterceptRequest(WebView w,WebResourceRequest request){
                    String html=request.getUrl().getHost().equals("widget.invalid")?
                        "<body style='background:blue;color:white' onclick=\"parent.postMessage('pressed','https://top.invalid')\">Widget</body>":
                        "<meta name='viewport' content='width=device-width,initial-scale=1'><body style='margin:0'>"+
                        "<iframe style='border:0;width:90%;height:170px' src='https://widget.invalid/panel'></iframe>"+
                        "<canvas width=260 height=144 style='display:block;touch-action:none'></canvas>"+
                        "<script>let c=document.querySelector('canvas'),g=c.getContext('2d');g.fillStyle='red';g.fillRect(0,0,210,130);"+
                        "onmessage=e=>{if(e.origin==='https://widget.invalid')document.title=e.data};"+
                        "c.addEventListener('pointermove',()=>document.title='drawn')</script></body>";
                    return new WebResourceResponse("text/html","UTF-8",new ByteArrayInputStream(html.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
                }
                public void onPageFinished(WebView w,String url){if(url.startsWith("https://top.invalid/"))ready.countDown();}
            });
            web.loadUrl("https://top.invalid/");
        });
        try{
            require(ready.await(10,TimeUnit.SECONDS),"test page");
            Thread.sleep(800);
            require("true".equals(js("document.querySelector('iframe').contentDocument===null")),"frame isolation");
            JSONArray surfaces=new JSONObject(js(script+"()")).getJSONArray("regions");
            require(surfaces.length()==2,"surface count");
            int width=web.getWidth(),height=web.getHeight();
            for(int i=0;i<2;i++){
                JSONObject item=surfaces.getJSONObject(i);
                boolean frame=item.getString("kind").equals("iframe");
                require(item.getString("source").equals(frame?"https://widget.invalid":"https://top.invalid"),"declared origin");
                Rect r=Region.bounds(item.getJSONArray("box"),width,height);
                CompletableFuture<Bitmap> snapshot=new CompletableFuture<>();
                test.runOnMainSync(()->Region.capture(owner.getWindow(),web,r,new Handler(Looper.getMainLooper()),snapshot::complete));
                Bitmap image=snapshot.get(4,TimeUnit.SECONDS);
                require(image!=null && Region.hasContent(image),"nonempty preview");
                int color=image.getPixel(image.getWidth()/2,image.getHeight()/2);
                require(frame?Color.blue(color)>200 && Color.red(color)<50:Color.red(color)>200 && Color.blue(color)<50,"crop pixels");
                CountDownLatch sent=new CountDownLatch(1);
                test.runOnMainSync(()->{
                    Region step=new Region(owner.getWindow(),web,null,script,v->{},ignored->sent.countDown());
                    step.dispatch(new Frame(image,r),frame?new int[]{500,500}:new int[]{120,120,300,300,500,500,700,700});
                });
                require(sent.await(3,TimeUnit.SECONDS),"touch not dispatched");
                Thread.sleep(400);
                require(js("document.title").contains(frame?"pressed":"drawn"),"no independent touch receipt");
            }
            js("document.body.innerHTML='<canvas width=300 height=200 style=position:fixed;top:0;left:0></canvas>';true");
            require(!"null".equals(js(script+"([100,100])")),"visible canvas corner");
            js("document.body.insertAdjacentHTML('beforeend','<button style=position:fixed;top:0;left:0;width:65px;height:60px;opacity:0></button>');true");
            require("null".equals(js(script+"([100,100])")),"invisible overlay away from center");
            js("let secret=document.createElement('input');secret.type='password';document.body.append(secret);true");
            require("null".equals(js(script+"()")),"password guard");
        }finally{
            test.runOnMainSync(()->{owner.finish();web.destroy();});
        }
    }
}

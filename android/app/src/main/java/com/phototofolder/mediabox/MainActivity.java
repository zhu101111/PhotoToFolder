package com.phototofolder.mediabox;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.graphics.drawable.*;
import android.net.Uri;
import android.os.*;
import android.view.*;
import android.view.inputmethod.InputMethodManager;
import android.webkit.*;
import android.widget.*;
import org.json.*;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;

public final class MainActivity extends Activity {
    private static final int INK=0xff123737, MUTED=0xff526e6c, TEAL=0xff006e67, WHITE=Color.WHITE;
    private final ExecutorService pictures=Executors.newFixedThreadPool(3);
    private final ExecutorService saves=Executors.newSingleThreadExecutor();
    private final List<Item> items=new ArrayList<>();
    private FrameLayout root;
    private LinearLayout home, browser, results;
    private WebView web;
    private EditText input;
    private TextView site, status, select, download, extract;
    private ProgressBar bar;
    private String script, platform;
    private MediaFiles media;
    private boolean saving, automatic;
    private int revision;
    private static final class Item {
        String src, thumb;
        boolean video, saved;
        CheckBox check;
    }

    private int dp(int x){ return Math.round(x*getResources().getDisplayMetrics().density); }
    private void pad(View v,int h,int y){ v.setPadding(dp(h),dp(y),dp(h),dp(y)); }
    private LinearLayout box(boolean vertical){
        LinearLayout l=new LinearLayout(this);
        l.setOrientation(vertical?LinearLayout.VERTICAL:LinearLayout.HORIZONTAL);
        l.setGravity(Gravity.CENTER_VERTICAL);
        return l;
    }
    private GradientDrawable surface(int color,int radius){
        GradientDrawable d=new GradientDrawable();d.setColor(color);d.setCornerRadius(dp(radius));return d;
    }
    private TextView label(String text,int size,int color,boolean bold){
        TextView v=new TextView(this);v.setText(text);v.setTextSize(size);v.setTextColor(color);
        if(bold)v.setTypeface(Typeface.DEFAULT_BOLD);return v;
    }
    private TextView button(String text,boolean primary,Runnable click){
        TextView v=label(text,15,primary?WHITE:TEAL,true);
        v.setGravity(Gravity.CENTER);v.setMinHeight(dp(48));pad(v,12,8);
        v.setBackground(new RippleDrawable(android.content.res.ColorStateList.valueOf(0x3000b6a0),surface(primary?TEAL:WHITE,16),null));
        v.setOnClickListener(x->{x.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);click.run();});
        return v;
    }
    private void row(LinearLayout parent,View v,int top){
        LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(-1,-2);p.topMargin=dp(top);parent.addView(v,p);
    }
    private void flex(LinearLayout parent,View v,int left){
        LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(0,-2,1);p.leftMargin=dp(left);parent.addView(v,p);
    }
    private void message(String s){Toast.makeText(this,s,Toast.LENGTH_LONG).show();}
    private void show(View v){
        for(int i=0;i<root.getChildCount();i++)root.getChildAt(i).setVisibility(root.getChildAt(i)==v?View.VISIBLE:View.GONE);
    }
    @Override public void onCreate(Bundle state){
        super.onCreate(state);
        root=new FrameLayout(this);
        root.setBackground(new GradientDrawable(GradientDrawable.Orientation.TL_BR,new int[]{0xffd6f3ea,0xfff5f8f8,0xffe8eef5}));
        root.setOnApplyWindowInsetsListener((v,insets)->{
            v.setPadding(insets.getSystemWindowInsetLeft(),insets.getSystemWindowInsetTop(),
                insets.getSystemWindowInsetRight(),insets.getSystemWindowInsetBottom());
            return insets.consumeSystemWindowInsets();
        });
        getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LAYOUT_STABLE|View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN|
            View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR|View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        setContentView(root);
        try (Scanner sc=new Scanner(getAssets().open("extract.js"),"UTF-8")) {script=sc.useDelimiter("\\A").next();}
        catch(IOException e){message("提取组件缺失");finish();return;}
        home=box(true);
        ScrollView scroll=new ScrollView(this);
        LinearLayout content=box(true);pad(content,22,26);scroll.addView(content);home.addView(scroll,-1,-1);
        LinearLayout logo=box(false);
        ImageView icon=new ImageView(this);icon.setImageResource(R.drawable.box_icon);
        icon.setBackground(surface(WHITE,13));icon.setClipToOutline(true);logo.addView(icon,dp(44),dp(44));
        flex(logo,label("媒体魔盒",21,INK,true),12);row(content,logo,8);
        row(content,label("提取作品",31,INK,true),36);
        row(content,label("复制抖音或小红书的分享内容，预览后再保存。",15,MUTED,false),8);
        input=new EditText(this);input.setMinLines(4);input.setMaxLines(6);input.setHint("粘贴分享链接或整段分享文字");
        input.setHintTextColor(MUTED);input.setTextColor(INK);input.setTextSize(16);input.setGravity(Gravity.TOP);
        pad(input,18,18);input.setBackground(surface(WHITE,22));row(content,input,22);
        LinearLayout actions=box(false);
        actions.addView(button("粘贴",false,()->{
            ClipData clip=getSystemService(ClipboardManager.class).getPrimaryClip();
            if(clip!=null && clip.getItemCount()>0)input.setText(clip.getItemAt(0).coerceToText(this));
        }));
        flex(actions,button("提取并预览",true,this::fromText),12);row(content,actions,12);
        row(content,label("打开平台",18,INK,true),34);
        LinearLayout sites=box(false);
        flex(sites,button("抖音  ↗",false,()->open("https://www.douyin.com/",false)),0);
        flex(sites,button("小红书  ↗",false,()->open("https://www.xiaohongshu.com/explore",false)),12);
        row(content,sites,12);
        row(content,label("需要登录时，打开对应平台，进入作品详情后点「提取当前作品」。请仅保存有权下载的内容。",13,MUTED,false),14);
        root.addView(home);
        initBrowser();
        show(home);
        if(Intent.ACTION_SEND.equals(getIntent().getAction())){
            input.setText(getIntent().getCharSequenceExtra(Intent.EXTRA_TEXT));
            if(Links.share(input.getText().toString())!=null)fromText();
        }
    }
    private void fromText(){
        String uri=Links.share(input.getText().toString());
        if(uri==null){message("请粘贴抖音或小红书分享链接");return;}
        open(uri,true);
    }
    private void initBrowser(){
        browser=box(true);root.addView(browser);
        LinearLayout top=box(false);pad(top,10,6);
        top.addView(button("首页",false,this::backHome));
        site=label("",14,INK,true);site.setGravity(Gravity.CENTER);site.setMaxLines(2);
        flex(top,site,6);top.addView(button("刷新",false,()->web.reload()));row(browser,top,0);
        bar=new ProgressBar(this,null,android.R.attr.progressBarStyleHorizontal);
        browser.addView(bar,-1,dp(3));
        web=new WebView(this);
        WebSettings settings=web.getSettings();
        settings.setJavaScriptEnabled(true);settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);settings.setAllowContentAccess(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        CookieManager.getInstance().setAcceptThirdPartyCookies(web,false);
        web.setWebChromeClient(new WebChromeClient(){
            @Override public void onProgressChanged(WebView w,int progress){bar.setProgress(progress);}
        });
        web.setWebViewClient(new WebViewClient(){
            @Override public boolean shouldOverrideUrlLoading(WebView v,WebResourceRequest r){
                String u=r.getUrl().toString();
                return r.isForMainFrame() ? !Links.page(u) : !"https".equals(r.getUrl().getScheme());
            }
            @Override public void onPageStarted(WebView w,String url,Bitmap favicon){
                revision++;
                if(!Links.page(url)){w.stopLoading();automatic=false;return;}
                site.setText(Uri.parse(url).getHost());
                extract.setText("提取当前作品");
            }
            @Override public void onPageFinished(WebView w,String url){
                if(!automatic || !url.equals(w.getUrl()) || !Links.page(url))return;
                int page=revision;
                w.postDelayed(()->{if(automatic && page==revision && browser.isShown())scan(2);},900);
            }
            @Override public void onReceivedError(WebView w,WebResourceRequest r,WebResourceError e){
                if(r.isForMainFrame()){automatic=false;message("页面未能加载，请检查网络或刷新");}
            }
        });
        browser.addView(web,new LinearLayout.LayoutParams(-1,0,1));
        LinearLayout bottom=box(false);pad(bottom,12,10);
        bottom.addView(button("返回",false,this::navigateBack));
        extract=button("提取当前作品",true,()->scan(0));flex(bottom,extract,12);row(browser,bottom,0);
    }
    private void open(String url,boolean auto){
        getSystemService(android.view.inputmethod.InputMethodManager.class).hideSoftInputFromWindow(input.getWindowToken(),0);
        revision++;automatic=auto;web.stopLoading();web.clearHistory();show(browser);web.onResume();web.loadUrl(url);
    }
    private void backHome(){
        automatic=false;revision++;web.stopLoading();web.onPause();show(home);
    }
    private void scan(int retry){
        automatic=false;
        String url=web.getUrl();
        if(!Links.page(url)){message("请先打开作品详情");return;}
        int page=++revision;
        extract.setText("正在提取…");
        web.evaluateJavascript(script,raw->{
            if(revision!=page || !url.equals(web.getUrl()) || !browser.isShown())return;
            items.clear();
            try {
                JSONArray data=new JSONArray(raw);
                Set<String> found=new HashSet<>();
                for(int i=0;i<Math.min(data.length(),80);i++){
                    JSONObject ob=data.getJSONObject(i);
                    Item item=new Item();item.src=ob.getString("url");item.video=ob.optBoolean("video");
                    item.thumb=ob.optString("thumb").replaceFirst("^http:","https:");
                    if(Links.media(item.src) && found.add(item.src))items.add(item);
                }
            } catch(Exception ignored){}
            if(items.isEmpty() && retry>0){
                web.postDelayed(()->{if(revision==page && browser.isShown())scan(retry-1);},1300);return;
            }
            extract.setText("提取当前作品");
            if(items.isEmpty()){message("暂未找到可下载的图片或视频。请打开作品详情、完成登录或播放视频后再试。");return;}
            boolean dy=Links.matches(url,Links.DY);
            platform=dy?"抖音":"小红书";
            media=new MediaFiles(web.getSettings().getUserAgentString(),dy);
            preview();
        });
    }

    private void preview(){
        automatic=false;
        web.evaluateJavascript("document.querySelectorAll('video').forEach(v=>v.pause())",null);
        web.onPause();
        results=box(true);pad(results,16,12);root.addView(results);show(results);
        LinearLayout top=box(false);
        top.addView(button("返回",false,this::navigateBack));
        flex(top,label(platform+" · "+items.size()+" 项",16,INK,true),12);
        select=button("取消全选",false,()->{
            boolean all=true;
            for(Item i:items)if(!i.saved && !i.check.isChecked())all=false;
            for(Item i:items)if(!i.saved)i.check.setChecked(!all);
        });
        top.addView(select);row(results,top,0);
        ScrollView scroll=new ScrollView(this);
        LinearLayout list=box(true);scroll.addView(list);
        results.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
        status=label("点缩略图预览，勾选后保存到系统相册",14,MUTED,false);
        row(results,status,10);
        download=button("下载所选",true,this::saveSelected);row(results,download,10);
        int n=0;
        for(Item i:items){
            LinearLayout card=box(false);card.setBackground(surface(WHITE,18));pad(card,10,10);
            ImageView image=new ImageView(this);
            image.setScaleType(ImageView.ScaleType.CENTER_CROP);
            image.setImageResource(i.video?android.R.drawable.ic_media_play:android.R.drawable.ic_menu_gallery);
            card.addView(image,new LinearLayout.LayoutParams(dp(88),dp(88)));
            imageLoad(image, i.video?i.thumb:i.src,320);
            flex(card,label((i.video?"▶  视频":"图片")+"  "+(++n)+"\n点击预览",15,INK,true),14);
            card.setOnClickListener(v->viewItem(i));
            i.check=new CheckBox(this);i.check.setChecked(true);
            i.check.setContentDescription("选择第 "+n+" 项");
            i.check.setOnCheckedChangeListener((v,on)->refresh());
            card.addView(i.check);row(list,card,10);
        }
        refresh();
    }
    private void imageLoad(ImageView image,String src,int size){
        if(src.isEmpty())return;
        MediaFiles source=media;
        LinearLayout screen=results;
        pictures.execute(()->{
            try{
                Bitmap bitmap=source.thumbnail(src,size);
                runOnUiThread(()->{if(screen==results && bitmap!=null)image.setImageBitmap(bitmap);});
            }catch(Exception e){
                if(size>320)runOnUiThread(()->{if(image.isAttachedToWindow())message("图片预览失败，请重新提取");});
            }
        });
    }
    private void viewItem(Item i){
        Dialog dialog=new Dialog(this,android.R.style.Theme_Black_NoTitleBar);
        FrameLayout frame=new FrameLayout(this);
        if(i.video){
            VideoView video=new VideoView(this);
            frame.addView(video,new FrameLayout.LayoutParams(-1,-1,Gravity.CENTER));
            video.setMediaController(new MediaController(this));
            video.setOnErrorListener((v,a,b)->{message("无法播放，请刷新作品后重新提取");dialog.dismiss();return true;});
            dialog.setOnDismissListener(d->video.stopPlayback());
            video.setVideoURI(Uri.parse(i.src),Collections.singletonMap("Referer",
                platform.equals("抖音")?"https://www.douyin.com/":"https://www.xiaohongshu.com/"));
            video.start();
        }else{
            ImageView image=new ImageView(this);frame.addView(image);
            image.setOnClickListener(v->dialog.dismiss());imageLoad(image,i.src,1440);
        }
        FrameLayout.LayoutParams close=new FrameLayout.LayoutParams(-2,-2,Gravity.TOP|Gravity.END);
        close.setMargins(0,dp(48),dp(16),0);
        frame.addView(button("关闭",false,dialog::dismiss),close);
        dialog.setContentView(frame);dialog.show();
    }
    private void refresh(){
        int count=0,left=0;
        for(Item i:items){
            i.check.setEnabled(!saving && !i.saved);
            if(!i.saved){left++;if(i.check.isChecked())count++;}
        }
        select.setText(count==left?"取消全选":"全选");
        select.setEnabled(!saving && left>0);
        download.setEnabled(!saving && count>0);
        download.setAlpha(download.isEnabled()?1f:0.55f);
        download.setText(saving?"正在保存…":left==0?"已全部保存":"下载所选（"+count+"）");
    }
    private void saveSelected(){
        if(saving)return;
        List<Item> batch=new ArrayList<>();
        for(Item i:items)if(!i.saved && i.check.isChecked())batch.add(i);
        if(batch.isEmpty())return;
        saving=true;refresh();status.setText("准备保存 "+batch.size()+" 项");
        saves.execute(()->{
            int done=0,success=0;
            for(Item i:batch){
                if(Thread.currentThread().isInterrupted())return;
                boolean ok=false;
                try{media.save(getContentResolver(),i.src,i.video,platform);success++;ok=true;}
                catch(Exception ignored){}
                boolean saved=ok;
                int count=++done, good=success;
                runOnUiThread(()->{
                    if(isDestroyed())return;
                    if(saved){i.saved=true;i.check.setChecked(false);i.check.setText("已保存");}
                    saving=count<batch.size();
                    status.setText(saving?"正在保存 "+count+" / "+batch.size():
                        "已保存 "+good+" 项到「"+platform+"」"+(good<count?"，失败 "+(count-good)+" 项，可重试":""));
                    refresh();
                });
            }
        });
    }
    private void navigateBack(){
        if(saving){message("请等待保存完成");return;}
        if(results!=null && results.isShown()){
            root.removeView(results);results=null;show(browser);web.onResume();
        }else if(browser.isShown()){
            if(web.canGoBack())web.goBack();else backHome();
        }else finish();
    }
    @Override public void onBackPressed(){navigateBack();}
    @Override protected void onPause(){super.onPause();web.onPause();CookieManager.getInstance().flush();}
    @Override protected void onResume(){super.onResume();if(browser.isShown())web.onResume();}
    @Override protected void onDestroy(){
        revision++;pictures.shutdownNow();saves.shutdownNow();
        browser.removeView(web);web.destroy();super.onDestroy();
    }
}

package com.phototofolder.mediabox;

import android.content.*;
import android.graphics.*;
import android.net.Uri;
import android.provider.MediaStore;
import java.io.*;
import java.net.*;
import java.util.UUID;

final class MediaFiles {
    private final String agent, referer;
    MediaFiles(String agent, boolean dy) {
        this.agent=agent;
        referer=dy ? "https://www.douyin.com/" : "https://www.xiaohongshu.com/";
    }
    private HttpURLConnection open(String url) throws IOException {
        for (int i=0;i<6;i++) {
            if (!Links.media(url)) throw new IOException("媒体地址不在支持范围");
            HttpURLConnection c=(HttpURLConnection)new URL(url).openConnection();
            c.setInstanceFollowRedirects(false);
            c.setConnectTimeout(10000);
            c.setReadTimeout(20000);
            c.setRequestProperty("User-Agent",agent);
            c.setRequestProperty("Referer",referer);
            c.setRequestProperty("Accept-Encoding","identity");
            try {
                int status=c.getResponseCode();
                if (status==200) return c;
                if (status<300 || status>=400 || c.getHeaderField("Location")==null)
                    throw new IOException("服务器返回 "+status+"，请重新提取");
                url=new URL(c.getURL(),c.getHeaderField("Location")).toString();
            } catch (IOException e) { c.disconnect(); throw e; }
            c.disconnect();
        }
        throw new IOException("跳转次数过多");
    }

    Bitmap thumbnail(String src, int size) throws IOException {
        HttpURLConnection c=open(src);
        try (InputStream in=c.getInputStream(); ByteArrayOutputStream buffer=new ByteArrayOutputStream()) {
            byte[] bytes=new byte[32768];
            int n;
            while ((n=in.read(bytes))!=-1) {
                if (buffer.size()+n>10*1024*1024 || Thread.currentThread().isInterrupted()) return null;
                buffer.write(bytes,0,n);
            }
            byte[] data=buffer.toByteArray();
            BitmapFactory.Options options=new BitmapFactory.Options();
            options.inJustDecodeBounds=true;
            options.inSampleSize=1;
            BitmapFactory.decodeByteArray(data,0,data.length,options);
            if (options.outWidth<=0 || options.outHeight<=0) return null;
            while (Math.max(options.outWidth,options.outHeight)/options.inSampleSize>size*1.5)
                options.inSampleSize*=2;
            options.inJustDecodeBounds=false;
            return BitmapFactory.decodeByteArray(data,0,data.length,options);
        } finally { c.disconnect(); }
    }

    String save(ContentResolver resolver, String src, boolean video, String platform) throws IOException {
        HttpURLConnection c=open(src);
        Uri pending=null;
        try (BufferedInputStream input=new BufferedInputStream(c.getInputStream())) {
            byte[] data=new byte[65536];
            new DataInputStream(input).readFully(data,0,12);
            String type=Links.type(data,12);
            if (type==null || video!=type.startsWith("video/")) throw new IOException("返回内容与媒体类型不符，请重新提取");
            String ext=type.equals("image/jpeg")?"jpg":type.substring(type.indexOf('/')+1);
            String filename=platform+"_"+System.currentTimeMillis()+"_"+UUID.randomUUID().toString().substring(0,6)+"."+ext;
            ContentValues values=new ContentValues();
            values.put(MediaStore.MediaColumns.DISPLAY_NAME,filename);
            values.put(MediaStore.MediaColumns.MIME_TYPE,type);
            values.put(MediaStore.MediaColumns.RELATIVE_PATH,(video?"Movies/":"Pictures/")+"媒体魔盒/"+platform);
            values.put(MediaStore.MediaColumns.IS_PENDING,1);
            pending=resolver.insert(video?MediaStore.Video.Media.EXTERNAL_CONTENT_URI:MediaStore.Images.Media.EXTERNAL_CONTENT_URI,values);
            if (pending==null) throw new IOException("无法创建相册文件");
            long written=12;
            try (OutputStream out=resolver.openOutputStream(pending,"w")) {
                if (out==null) throw new IOException("相册不可写");
                out.write(data,0,12);
                int n;
                while ((n=input.read(data))!=-1) {
                    if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException();
                    out.write(data,0,n);
                    written+=n;
                }
            }
            if (written<=12 || (c.getContentLengthLong()>0 && written!=c.getContentLengthLong()))
                throw new IOException("文件不完整，请重试");
            values.clear();
            values.put(MediaStore.MediaColumns.IS_PENDING,0);
            if (resolver.update(pending,values,null,null)!=1) throw new IOException("保存未完成");
            pending=null;
            return filename;
        } finally {
            c.disconnect();
            if (pending!=null) resolver.delete(pending,null,null);
        }
    }
}

const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const code = fs.readFileSync(__dirname+"/app/src/main/assets/extract.js","utf8");
function scan(url,data){
    const result = vm.runInNewContext(code,{
        window:{__INITIAL_STATE__:data,_ROUTER_DATA:data},location:new URL(url),URL,
        document:{querySelectorAll:()=>[],querySelector:()=>null,images:[]}
    });
    return Array.from(result, x=>[x.url,x.video]);
}
const mp4="https://v.douyinvod.com/a.mp4";
const dy="https://www.iesdouyin.com/share/video/7541234567890123456/";
const video={play_addr:{url_list:[mp4]}};
assert.deepEqual(scan(dy,{aweme_id:"7541234567890123456",video}),[[mp4,true]]);
const img="https://ci.xhscdn.com/a.jpg";
const note="https://www.xiaohongshu.com/explore/abcd12345678901234567890";
assert.deepEqual(scan(note,[{noteId:"abcd12345678901234567890",imageList:[{urlDefault:img},{urlDefault:img+"?2"}]},
    {noteId:"other",imageList:[{urlDefault:img+"?3"}]}]),[[img,false],[img+"?2",false]]);
assert.deepEqual(scan(dy,{}),[]);
assert.deepEqual(scan(note,{aweme_id:"7541234567890123456",video}),[]);
const motion="https://sns-video.xhscdn.com/a.mp4";
const stream={h264:[{masterUrl:motion}]};
const noteId="abcd12345678901234567890";
assert.deepEqual(scan(note,{noteId,imageList:[{urlDefault:img,livePhoto:true,stream}]}),[[img,false],[motion,true]]);
assert.deepEqual(scan(note,{noteId,type:"video",video:{media:{stream}},imageList:[{urlDefault:img}]}),[[motion,true]]);
const photo="https://p.douyinpic.com/a.jpg";
assert.deepEqual(scan(dy,{aweme_id:"7541234567890123456",images:[{url_list:[photo]}]}),[[photo,false]]);
console.log("Extraction tests passed");

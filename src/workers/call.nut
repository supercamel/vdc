// One voice gateway per call, broadcast or watched stream. Native code sees
// media packets and DAVE messages only. The websocket stays in SQGI.
local GLib=import("GLib")
local Gio=import("Gio")
local Soup=import("Soup","3.0")
local Media=import("Vdc","1.0")
local MODE="aead_xchacha20_poly1305_rtpsize"

class Call {
    opts=null
    report=null
    media=null
    http=null
    ws=null
    cancel=null
    ready=false
    encrypted=false
    closed=false
    seq=-1
    version=0
    heartbeat=0
    deadline=0
    next_beat=0
    waiting=false
    audio=0
    video=0
    repair=0
    view=null
    target=null
    sources=null
    settings=null
    camera=null
    broadcasting=false
    viewer=false

    constructor(options,output) {
        opts=options
        report=output
        media=Media.create()
        sources={}
        settings={muted=true,deaf=false,input_device="",input_gain=100,camera=null}
        viewer=opts.get("stream",false) && "view" in opts
        broadcasting="share" in opts
        if(viewer){view=opts.view; target=opts.target}
    }

    function emit(msg) {
        if(closed) return
        if(viewer) msg.view <- view
        if(broadcasting) msg.share <- opts.share
        report(msg)
    }

    function close() {
        if(closed) return
        closed=true
        if(cancel!=null) cancel.cancel()
        if(ws!=null) {
            try { if(ws.get_state()==Soup.WebsocketState.open) ws.close(1000,null) } catch(_) {}
            ws=null
        }
        if(http!=null) http.abort()
        Media.free(media)
        media=null
    }

    function fail(reason) {
        if(closed) return
        emit({error=reason})
        close()
    }

    function connect() {
        if(closed) return
        local endpoint=opts.endpoint
        if(endpoint.find("wss://")==0) endpoint=endpoint.slice(6)
        endpoint=endpoint.strip("/")
        open_socket("wss://"+endpoint+"/?v=8")
    }

    function open_socket(url) {
        http=Soup.Session.new()
        cancel=Gio.Cancellable.new()
        deadline=GLib.get_monotonic_time()+16000000
        local req=Soup.Message.new("GET",url)
        local self=this
        http.websocket_connect_async(req,null,null,GLib.PRIORITY_DEFAULT,cancel,function(session,res) {
            if(self.closed) return
            try {
                local socket=session.websocket_connect_finish(res)
                self.ws=socket
                socket.connect("message",function(type,bytes) {
                    if(self.closed) return
                    try {
                        local stream=Gio.MemoryInputStream.new_from_bytes(bytes)
                        local raw=stream.read_bytes(8388608,null).get_data()
                        if(type==Soup.WebsocketDataType.binary) self.binary(raw)
                        else self.message(sqgi.json.parse(raw))
                    } catch(_) { self.fail("Could not process voice gateway message") }
                })
                socket.connect("closed",function() {
                    if(!self.closed) self.fail("Voice connection closed ("+self.ws.get_close_code()+")")
                })
                socket.connect("error",function(_) { self.fail("Voice connection interrupted") })
            } catch(_) { self.fail("Could not connect to voice server") }
        })
    }

    function send(op,data) {
        ws.send_text(sqgi.json.stringify({op=op,d=data}))
    }
    function group(v) {
        version=v
        local id=opts.stream ? (opts.server_id.tointeger()-1).tostring() : opts.channel_id
        local package=Media.start(media,opts.user_id,id,v)
        if(package==null) {fail("Discord did not negotiate supported call encryption");return}
        ws.send_message(Soup.WebsocketDataType.binary,package)
    }

    function activate() {
        if(!Media.transition(media)) {fail("Unable to install voice encryption keys");return}
        if(!encrypted && !opts.stream) emit({encrypted=true})
        encrypted=true
        controls(settings)
    }

    function prepare(tid,v) {
        if(!v || v>Media.protocol()) {fail("Unsupported voice encryption transition");return}
        if(tid) send(23,{transition_id=tid})
        else activate()
    }

    function binary(raw) {
        if(raw.len()<4) return
        seq=(raw[0]<<8)|raw[1]
        local op=raw[2]
        if(op==25 || op==27) {
            local reply=Media.mls(media,op,GLib.Bytes.new(raw.slice(3)))
            if(reply!=null) ws.send_message(Soup.WebsocketDataType.binary,reply)
        } else if((op==29 || op==30) && raw.len()>5) {
            local tid=(raw[3]<<8)|raw[4]
            local result=Media.commit(media,op,GLib.Bytes.new(raw.slice(5)))
            if(result>0) prepare(tid,version)
            if(result<0) {
                send(31,{transition_id=tid})
                group(version)
            }
        }
    }

    function member(uid,ssrc=0) {
        if(viewer && uid.tostring()!=target) ssrc=0
        Media.member(media,uid.tostring(),ssrc,true)
    }

    function message(msg) {
        seq=msg.get("seq",seq)
        local op=msg.op,d=msg.get("d",null)
        if(op==8) {
            heartbeat=d.heartbeat_interval.tointeger()*1000
            next_beat=GLib.get_monotonic_time()+heartbeat
            send(0,{server_id=opts.server_id,user_id=opts.user_id,session_id=opts.session_id,
                token=opts.token,max_dave_protocol_version=Media.protocol(),video=true,
                streams=viewer ? [] : [{type=broadcasting?"screen":"video",rid="100",quality=100}]})
        } else if(op==2) {
            if(d.modes.find(MODE)==null) {fail("Unsupported voice transport");return}
            audio=d.ssrc
            video=audio+1
            repair=audio+2
            foreach(layer in d.get("streams",[])) if(layer.get("type","")=="video") {
                if(layer.get("ssrc",0)) video=layer.ssrc
                if(layer.get("rtx_ssrc",0)) repair=layer.rtx_ssrc
                break
            }
            emit({status="Discovering voice UDP address…"})
            if(!Media.open(media,d.ip,d.port,audio,video,repair)) fail("Could not open voice UDP")
        } else if(op==4) {
            if(d.mode!=MODE || d.secret_key.len()!=32) {fail("Invalid voice transport");return}
            local key=""
            foreach(byte in d.secret_key) key+=byte.tochar()
            if(!Media.key(media,GLib.Bytes.new(key))) {fail("Voice transport negotiation failed");return}
            group(d.get("dave_protocol_version",0))
            if(closed) return
            ready=true
            if(!opts.stream) send(5,{speaking=0,delay=0,ssrc=audio})
            emit({ready=true})
            if(viewer || sources.len()) subscribe()
            if(broadcasting) {
                Media.camera(media,"screen")
                emit({live=false})
            }
        } else if(op==6) waiting=false
        else if(op==11) {
            foreach(uid in d.get("user_ids",[])) member(uid)
        } else if((op==5 || op==12) && "user_id" in d) {
            local ssrc=d.get("audio_ssrc",null)
            if(!ssrc) ssrc=d.get("ssrc",0)
            member(d.user_id,ssrc?ssrc:0)
            if(op==12 && !broadcasting) remote(d.user_id.tostring(),d)
        } else if(op==13) {
            local uid=d.user_id.tostring()
            remote(uid,{})
            Media.member(media,uid,0,false)
            if(viewer && uid==target) fail("Screen share ended")
        } else if(op==21) prepare(d.transition_id,d.protocol_version)
        else if(op==22) activate()
        else if(op==24 && d.epoch==1) group(d.protocol_version)
    }

    function remote(uid,data) {
        if(uid==opts.user_id) return
        local layers=data.get("streams",[])
        if(!layers.len() && data.get("video_ssrc",0))
            layers=[{ssrc=data.video_ssrc,rtx_ssrc=data.get("rtx_ssrc",0)}]
        local best=null,score=-1,all=[]
        foreach(layer in layers) {
            if(!layer.get("ssrc",0)) continue
            all.append(layer.ssrc)
            local value=(layer.get("active",true)?1000:0)+layer.get("quality",0)
            if(value>score) {best=layer;score=value}
        }
        if(best!=null) sources[uid]<-{primary=best.ssrc,repair=best.get("rtx_ssrc",0),all=all}
        else if(uid in sources) delete sources[uid]
        if(!opts.stream) emit({camera_user=uid,available=best!=null})
        if(ready) subscribe()
    }

    function subscribe() {
        local selected=0,rtx=0,request={any=100,pixelCounts={}}
        foreach(uid,layer in sources) {
            if(uid==target) {selected=layer.primary;rtx=layer.repair}
            foreach(id in layer.all) request[id.tostring()] <- (uid==target && id==layer.primary)?100:0
        }
        if(selected) request.pixelCounts[selected.tostring()] <- 960*540
        Media.watch(media,target==null?"":target,selected,rtx?rtx:0)
        send(15,request)
    }

    function controls(data) {
        settings=data
        if(!ready || broadcasting || closed) return
        Media.audio(media,!viewer && encrypted && !data.muted,data.deaf,data.input_device,data.input_gain,false)
        if(!viewer && camera!=data.camera) {
            camera=data.camera
            Media.camera(media,camera==null?"":camera)
        }
    }

    function handle(ev) {
        local index=ev.find(" ")
        local what=index==null?ev:ev.slice(0,index)
        local value=index==null?"":ev.slice(index+1)
        if(what=="address") {
            local pair=split(value," ")
            local codecs=[{name="opus",type="audio",priority=1000,payload_type=120},
                {name="VP8",type="video",priority=1000,encode=!viewer,decode=true,payload_type=101,rtx_payload_type=102}]
            if(Media.h264()) codecs.append({name="H264",type="video",priority=2000,encode=false,decode=true,payload_type=103,rtx_payload_type=104})
            send(1,{protocol="udp",data={address=pair[0],port=pair[1].tointeger(),mode=MODE},codecs=codecs})
        } else if(what=="speaking") send(5,{speaking=value.tointeger(),delay=0,ssrc=audio})
        else if(what=="video") {
            local active=value=="1"
            send(12,{audio_ssrc=audio,video_ssrc=active?video:0,rtx_ssrc=active?repair:0,
                streams=active?[{type="video",rid="100",quality=100,active=true,ssrc=video,rtx_ssrc=repair,
                    max_bitrate=1200000,max_framerate=30,max_resolution={type="fixed",width=broadcasting?1280:640,height=broadcasting?720:480}}]:[]})
            if(broadcasting) emit({live=active})
        } else if(what=="mic") {
            local parts=split(value," ")
            emit({mic={peak=parts[0].tointeger(),rms=parts[1].tointeger(),sent=parts[2].tointeger(),
                rate=parts[3].tointeger(),source=settings.input_device}})
        } else if(what=="frame") emit({view=view,frame=value})
        else if(what=="preview") emit({preview=value})
        else if(what=="selected") {
            deadline=GLib.get_monotonic_time()+20000000
            emit({selected=true})
        } else if(what=="decoder") emit({view=view,error="Video decoder unavailable"})
        else if(what=="error") fail(value)
        else if(what=="warning") emit({warning=value})
        else if(what=="failed") {
            if(broadcasting) fail("Desktop capture unavailable")
            else if(opts.get("audio_tools",false)) fail("Could not open the microphone")
            else emit({failed=value})
        }
    }

    function tick(now) {
        if(closed) return
        if(!ready && deadline && now>=deadline) {fail("Voice connection timed out"); return}
        if(heartbeat && now>=next_beat) {
            if(waiting) {fail("Voice heartbeat timed out");return}
            waiting=true
            send(3,{t=GLib.get_real_time()/1000,seq_ack=seq})
            next_beat=now+heartbeat
        }
        Media.tick(media)
        while(!closed) {
            local ev=Media.next(media)
            if(ev==null) break
            handle(ev)
        }
    }
}

return Call

// Runs in its own SQGI process so opening a device cannot block GTK.
local GLib=import("GLib")
local Media=import("Vdc","1.0")
local Call=import("call.nut")
local loop=GLib.MainLoop.new(null,false)
local main=null,share=null,watch=null
local testing=false,finish=0,stats_at=0,stats_dir=null
local function report(msg) {
    print(sqgi.json.stringify(msg)+"\n")
    stdout.flush()
}
local function test(data) {
    main.settings.input_gain=data.input_gain
    Media.audio(main.media,true,false,main.settings.input_device,data.input_gain,true)
}
local function command(data) {
    if(main==null) {
        main=Call(data,report)
        if(data.get("audio_tools",false)) {
            if(data.get("test",false)) {
                testing=true
                finish=GLib.get_monotonic_time()+15000000
                main.settings.input_device=data.get("input_device","")
                test(data)
            } else {
                local devices=[]
                Media.devices(main.media)
                while(true) {
                    local line=Media.next(main.media)
                    if(line==null) break
                    local pos=line.find(" ",7)
                    if(pos!=null) devices.append({id=GLib.base64_decode(line.slice(7,pos)),name=line.slice(pos+1)})
                }
                report({devices=devices})
                main.close()
            }
        } else {
            if(GLib.getenv("VDC_AUDIO_STATS")=="1" || GLib.getenv("PISSCHORD_AUDIO_STATS")=="1") {
                stats_dir=GLib.get_user_cache_dir()+"/pisschord"
                GLib.mkdir_with_parents(stats_dir,448)
            }
            main.connect()
        }
    } else if(testing) test(data)
    else if("watch" in data) {
        if(watch!=null) {watch.close();watch=null}
        main.target=main.view=null
        if(data.watch=="screen") {
            watch=Call(data,report)
            watch.settings=main.settings
            watch.connect()
        } else if(data.watch=="camera") {
            main.target=data.target
            main.view=data.view
        }
        if(main.ready) main.subscribe()
    } else if("desktop" in data) {
        if(data.desktop=="start") {
            if(share!=null && !share.closed && share.opts.share==data.share) {
                share.opts=data
                share.connect()
            }
        } else {
            if(share!=null) {share.close();share=null}
            if(data.desktop=="select") {
                share=Call(data,report)
                Media.select_screen(share.media)
            }
        }
    } else {
        main.controls(data)
        if(watch!=null) watch.controls(data)
    }
}

if(!Media.init()) {
    report({error="Could not initialise GStreamer or the media codecs"})
    return
}
sqgi.timeout_add(6,function() {
    try {
        for(local i=0;i<32;i++) {
            local line=Media.input()
            if(line==null) break
            if(line=="EOF") {loop.quit();return false}
            command(sqgi.json.parse(line))
        }
        local now=GLib.get_monotonic_time()
        foreach(call in [main,share,watch]) {
            if(call==null || call.closed) continue
            try { call.tick(now) }
            catch(_) {call.fail("Media connection interrupted")}
        }
        if(main!=null && main.closed) {loop.quit();return false}
        if(testing && now>=finish) {report({finished=true});loop.quit();return false}
        if(stats_dir!=null && now>=stats_at) {
            stats_at=now+1000000
            try { GLib.file_set_contents(stats_dir+"/voice-stats.log",Media.stats(main.media)+"\n",-1) } catch(_) {}
        }
        return true
    } catch(_) {
        report({error="Voice worker could not process a command"})
        loop.quit()
        return false
    }
})
loop.run()
foreach(call in [share,watch,main]) if(call!=null) call.close()

local GLib=import("GLib")
local Gifs=import("../src/gifs.nut")
local state={me={id="1"},config={}}
local entries=[{url="https://example.org/share",src="https://example.org/loop.mp4",
    gif_src="https://example.org/small.gif",preview="https://example.org/thumb.png"},
    {url="https://example.org/share",src="https://example.org/small.gif"},
    {url="file:///bad",src="https://example.org/small.gif"},
    {url="https://example.org/hi @everyone",src="https://example.org/small.gif"},
    {url="https://example.org/second",src="https://example.org/tiny.mp4"}]
local requests=[]
local rest={request=async function(method,path) {
    assert(method=="GET")
    requests.append(path)
    if (path.find("/gifs/trending?")==0) return {categories=[{name="Dogs"},{name="dogs"},{name="Cats"}]}
    if (path.find("/gifs/suggest?")==0) return ["hi & bye", " Hello ", {name="Bye"}, null]
    return requests.len()==1 ? entries : {gifs=entries}
}}
async function test() {
    local trending=await Gifs.search(rest,"")
    assert(trending.len()==2 && trending[0].src=="https://example.org/small.gif")
    assert(requests[0].find("/gifs/trending-gifs?")==0)
    local search=await Gifs.search(rest,"hi & bye")
    assert(requests[1].find("/gifs/search?q=hi%20%26%20bye&")==0)
    assert(search.len()==2 && search[1].src=="https://example.org/tiny.mp4")
    assert((await Gifs.related(rest,"")).join(",")=="Dogs,Cats")
    assert((await Gifs.related(rest,"hi & bye")).join(",")=="Hello,Bye")
    Gifs.favorites(state).append(search[1])
    assert(Gifs.favorite_index(Gifs.favorites(state),search[1].url)==0)
    state.me={id="2"}
    assert(!Gifs.favorites(state).len())
}
local loop=GLib.MainLoop.new(null,false), error=null
test().then(function(_){loop.quit()}).catch(function(e){error=e;loop.quit()})
loop.run()
if (error!=null) throw error
print("GIF search, result validation and local favorites passed\n")

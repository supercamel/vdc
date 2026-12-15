// Send a provider's share link. The preview URL can be a smaller image
// or a muted video and is only used by the picker.
local GLib = import("GLib")

function link(value) {
    if (typeof(value) != "string" || value.find("https://") != 0 || value.len() <= 8) return null
    foreach (c in value) if (c <= 32 || c == '<' || c == '>') return null
    return value
}

function results(data) {
    if (typeof(data)=="table") data = data.get("gifs",data.get("results",[]))
    local items=[], seen={}
    if (typeof(data)!="array") return items
    foreach (row in data) {
        if (typeof(row)!="table") continue
        local url=link(row.get("url",null))
        if (url==null || url in seen) continue
        local src=link(row.get("src",null))
        local gif=link(row.get("gif_src",null))
        local preview=link(row.get("preview",null))
        if (src==null) src=gif!=null ? gif : preview
        if (src==null) continue
        if (gif!=null && src.find(".gif")==null) src=gif
        local title=row.get("title",null)
        seen[url] <- true
        items.append({url=url,src=src,preview=preview,title=typeof(title)=="string" && title!="" ? title : "GIF"})
    }
    return items
}

async function search(rest, query) {
    local path = query=="" ? "/gifs/trending-gifs?" :
        "/gifs/search?q=" + GLib.uri_escape_string(query,null,false) + "&"
    local data = await rest.request("GET", path + "media_format=gif&locale=en-US")
    return results(data)
}

// Discord returns a set of matches without a page cursor. Continue with
// suggested searches for the original term, or categories for Trending.
async function related(rest, query) {
    local path = query=="" ? "/gifs/trending?media_format=gif&locale=en-US" :
        "/gifs/suggest?q=" + GLib.uri_escape_string(query,null,false) + "&limit=5"
    local data = await rest.request("GET", path)
    if (typeof(data)=="table") data=data.get("categories",data.get("suggestions",[]))
    local terms=[], seen={}
    seen[query.tolower()] <- true
    if (typeof(data)=="array") foreach (row in data) {
        local term=typeof(row)=="table" ? row.get("name",row.get("query",null)) : row
        if (typeof(term)!="string") continue
        term=strip(term)
        if (term=="" || term.tolower() in seen) continue
        seen[term.tolower()] <- true
        terms.append(term)
    }
    return terms
}

function favorites(state) {
    if (state.me==null) return []
    local uid=state.me.id.tostring()
    if (!("gif_favorites" in state.config)) state.config.gif_favorites <- {}
    local by_user=state.config.gif_favorites
    if (!(uid in by_user)) by_user[uid] <- []
    return by_user[uid]
}

function favorite_index(items, url) {
    foreach (index, item in items) if (item.url==url) return index
    return null
}

return {search=search, related=related, results=results, favorites=favorites, favorite_index=favorite_index}

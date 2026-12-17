// Translation has its own HTTP session. Never forward Discord headers or
// put message text in the URL.
local GLib = import("GLib")
local Soup = import("Soup", "3.0")

local languages = [
    ["af","Afrikaans"], ["sq","Albanian"], ["am","Amharic"], ["ar","Arabic"], ["hy","Armenian"],
    ["az","Azerbaijani"], ["eu","Basque"], ["be","Belarusian"], ["bn","Bengali"], ["bs","Bosnian"],
    ["bg","Bulgarian"], ["ca","Catalan"], ["ceb","Cebuano"], ["zh-CN","Chinese (Simplified)"],
    ["zh-TW","Chinese (Traditional)"], ["hr","Croatian"], ["cs","Czech"], ["da","Danish"],
    ["nl","Dutch"], ["en","English"], ["eo","Esperanto"], ["et","Estonian"], ["tl","Filipino"],
    ["fi","Finnish"], ["fr","French"], ["fy","Frisian"], ["gl","Galician"], ["ka","Georgian"],
    ["de","German"], ["el","Greek"], ["gu","Gujarati"], ["ht","Haitian Creole"], ["ha","Hausa"],
    ["haw","Hawaiian"], ["he","Hebrew"], ["hi","Hindi"], ["hmn","Hmong"], ["hu","Hungarian"],
    ["is","Icelandic"], ["ig","Igbo"], ["id","Indonesian"], ["ga","Irish"], ["it","Italian"],
    ["ja","Japanese"], ["jw","Javanese"], ["kn","Kannada"], ["kk","Kazakh"], ["km","Khmer"],
    ["ko","Korean"], ["ku","Kurdish"], ["ky","Kyrgyz"], ["lo","Lao"], ["la","Latin"],
    ["lv","Latvian"], ["lt","Lithuanian"], ["lb","Luxembourgish"], ["mk","Macedonian"],
    ["mg","Malagasy"], ["ms","Malay"], ["ml","Malayalam"], ["mt","Maltese"], ["mi","Māori"],
    ["mr","Marathi"], ["mn","Mongolian"], ["my","Myanmar (Burmese)"], ["ne","Nepali"],
    ["no","Norwegian"], ["ny","Nyanja"], ["ps","Pashto"], ["fa","Persian"], ["pl","Polish"],
    ["pt","Portuguese"], ["pa","Punjabi"], ["ro","Romanian"], ["ru","Russian"], ["sm","Samoan"],
    ["gd","Scots Gaelic"], ["sr","Serbian"], ["st","Sesotho"], ["sn","Shona"], ["sd","Sindhi"],
    ["si","Sinhala"], ["sk","Slovak"], ["sl","Slovenian"], ["so","Somali"], ["es","Spanish"],
    ["su","Sundanese"], ["sw","Swahili"], ["sv","Swedish"], ["tg","Tajik"], ["ta","Tamil"],
    ["te","Telugu"], ["th","Thai"], ["tr","Turkish"], ["uk","Ukrainian"], ["ur","Urdu"],
    ["uz","Uzbek"], ["vi","Vietnamese"], ["cy","Welsh"], ["xh","Xhosa"], ["yi","Yiddish"],
    ["yo","Yoruba"], ["zu","Zulu"]
]

local function language(code) {
    if (code == "auto") return "Auto"
    foreach (entry in languages) if (entry[0] == code) return entry[1]
    return null
}

// Keep code, links, mentions and custom emoji intact, even when a translator
// reorders a sentence. Escape literal markers through the same mechanism.
local token = regexp(@"`+|https?://[^\s<>]+|<[@#:ta/][^>\s]+>|[@#][\w.\-]+|:\w+:|\[\[[0-9]+\]\]")
local marker = regexp(@"\[\[[0-9]+\]\]")

local function prepare(text) {
    local parts = [], saved = {}, pos = 0, has_text = false
    while (pos < text.len()) {
        local m = token.search(text, pos)
        local part = text.slice(pos, m == null ? text.len() : m.begin)
        parts.append(part)
        if (strip(part) != "") has_text = true
        if (m == null) break
        pos = m.end
        if (text[m.begin] == '`') {
            local fence = text.slice(m.begin, pos)
            local end = text.find(fence, pos)
            pos = end == null ? text.len() : end + fence.len()
        }
        local key = "[[" + saved.len() + "]]"
        saved[key] <- text.slice(m.begin, pos)
        parts.append(key)
    }
    if (!has_text) throw "No text to translate."
    return {query=parts.join(""), saved=saved}
}

local function decode(data, saved) {
    local bad = "Incomplete translation. Try again."
    if (typeof(data) != "table" || typeof(data.get("sentences", null)) != "array") throw bad
    local pieces = []
    foreach (sentence in data.sentences) {
        if (typeof(sentence) != "table" || typeof(sentence.get("trans", null)) != "string") throw bad
        pieces.append(sentence.trans)
    }
    local text = pieces.join("")
    if (strip(text) == "") throw bad
    local pos = 0, restored = [], remaining = clone saved
    while (pos < text.len()) {
        local m = marker.search(text, pos)
        if (m == null) break
        local key = text.slice(m.begin, m.end)
        if (!(key in remaining)) throw bad
        restored.append(text.slice(pos, m.begin))
        restored.append(remaining[key])
        delete remaining[key]
        pos = m.end
    }
    if (remaining.len()) throw bad
    restored.append(text.slice(pos))
    return {text=restored.join(""), source=data.get("src", null)}
}

local google_request = async function(query, source, target) {
    local url = "https://translate.googleapis.com/translate_a/single?client=gtx&dt=t&dj=1&sl=" +
        source + "&tl=" + target
    local session = Soup.Session.new()
    session.set_timeout(15)
    local msg = Soup.Message.new("POST", url)
    msg.set_flags(Soup.MessageFlags.no_redirect)
    local form = "q=" + GLib.uri_escape_string(query, null, false)
    msg.set_request_body_from_bytes("application/x-www-form-urlencoded", GLib.Bytes.new(form))
    local bytes = null
    try {
        bytes = await session.send_and_read_async(msg, GLib.PRIORITY_DEFAULT)
    } catch (e) { throw "Couldn’t reach Google Translate. Check your connection." }
    if (msg.get_status() == 429) throw "Too many translations. Try again in a moment."
    if (msg.get_status() != 200) throw "Google Translate is unavailable. Try again later."
    try { return sqgi.json.parse(bytes.get_data()) }
    catch (e) { throw "Couldn’t read the translation. Try again." }
}

async function translate(text, source, target, request = google_request) {
    if (!language(source) || !language(target) || target == "auto" || source == target)
        throw "Choose different languages."
    if (GLib.utf8_strlen(text, -1) > 5000) throw "Translate up to 5,000 characters at a time."
    local input = prepare(text)
    local data = await request(input.query, source, target)
    return decode(data, input.saved)
}

return {languages=languages, language=language, prepare=prepare, decode=decode, translate=translate}

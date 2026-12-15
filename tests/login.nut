// Offline sign-in fixture. The fake account never contacts Discord.
local GLib = import("GLib")
if (GLib.getenv("WAYLAND_DISPLAY") != "wayland-test" || GLib.getenv("GDK_BACKEND") != "wayland" ||
    GLib.getenv("DISPLAY") != null) throw "Run sqgi tests/headless.nut"
local Gtk = import("Gtk", "4.0")
local Adw = import("Adw", "1")
local Login = import("../src/ui/login_view.nut")
Adw.init()
GLib.log_set_always_fatal(GLib.LogLevelFlags.level_critical | GLib.LogLevelFlags.level_warning)

local state = {config={auth_type="bot", save_token=true, token="saved-fixture"}}
local request_count=0, verify_count=0, connected=0
local challenge = {mfa=true, ticket="fixture", totp=true}
local rest = {
    login_password=async function(email,pw) {
        assert(email=="test@example.invalid" && pw=="test")
        request_count++
        // Yield so duplicate submissions and resets can occur during the request.
        await sqgi.sleep(10)
        return challenge
    },
    submit_mfa_totp=async function(ticket,code) {
        assert(ticket=="fixture")
        verify_count++
        if (code=="111111") throw "Try again"
        assert(code=="012345")
        return {token="fixture"}
    }
}
local actions={connect_live=function(result,kind) {
    assert(result=="fixture" && kind=="user")
    connected++
}}
local view=Login.LoginView(state,rest,actions)
local win=Gtk.Window.new()
win.set_child(view.root)
win.present()
local stack=view.status_lbl.get_prev_sibling()
local page=stack.get_child_by_name("password")
local email=page.get_first_child(), password=email.get_next_sibling()
local remember=password.get_next_sibling()
local loop=GLib.MainLoop.new(null,false)
function sign_in() {
    email.set_text("test@example.invalid")
    password.set_text("test")
    password.emit("activate")
}
async function check() {
    await sqgi.sleep(100)
    assert(stack.get_visible_child_name()=="password")
    assert(stack.get_first_child().get_first_child().get_placeholder_text()=="Email or phone number")
    assert(win.get_focus().is_ancestor(email))
    email.emit("activate")
    assert(win.get_focus().is_ancestor(password))
    stack.set_visible_child_name("token")
    assert(stack.get_visible_child_name()=="token")
    assert(stack.get_visible_child().get_first_child().get_next_sibling().get_text()=="")
    view.reset_form("Signed out.")
    assert(stack.get_visible_child_name()=="password" && view.status_lbl.get_label()=="Signed out.")
    remember.set_active(false)
    sign_in()
    password.emit("activate")
    await sqgi.sleep(100)
    assert(request_count==1 && view.mfa_box.get_visible())
    assert(!password.get_visible() && password.get_text()=="" && !connected)
    view.mfa_box.get_last_child().emit("clicked")
    assert(view.mfa_ticket==null && !view.mfa_box.get_visible() && password.get_visible())
    sign_in()
    await sqgi.sleep(100)
    foreach (invalid in ["12345","12345x","1234567"]) {
        view.mfa_entry.set_text(invalid)
        view.mfa_entry.emit("activate")
    }
    assert(!verify_count)
    view.mfa_entry.set_text("111111")
    view.mfa_entry.emit("activate")
    await sqgi.sleep(100)
    assert(verify_count==1 && view.mfa_entry.get_text()=="" && !connected)
    assert(view.status_lbl.get_label().find("Try again")!=null)
    view.mfa_entry.set_text("012345")
    view.mfa_entry.emit("activate")
    await sqgi.sleep(100)
    assert(connected==1 && verify_count==2 && !state.config.save_token)
    assert(!view.mfa_box.get_visible() && view.mfa_ticket==null)
    view.reset_form()
    assert(email.get_text()=="" && !remember.get_active())
    challenge={mfa=true,totp=false,ticket="fixture"}
    sign_in()
    await sqgi.sleep(100)
    assert(!view.mfa_box.get_visible() && view.status_lbl.get_label().find("official Discord")!=null)
    challenge={token="fixture"}
    sign_in()
    view.reset_form()
    await sqgi.sleep(100)
    assert(connected==1 && view.status_lbl.get_label()=="")
    sign_in()
    await sqgi.sleep(100)
    assert(connected==2)
}
local failure=null
check().then(function(_) {loop.quit()}).catch(function(e) {failure=e;loop.quit()})
loop.run()
win.close()
if (failure!=null) throw failure
print("Password default, account switch, authenticator retry and sign-in passed\n")

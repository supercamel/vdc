// src/ui/login_view.nut — Email and password, 2FA and optional token sign-in.

local Gtk = import("Gtk", "4.0")
local Icon = import("../app_icon.nut")
local W   = import("widgets.nut")

class LoginView {
    state = null
    rest = null
    actions = null

    root = null
    reset_form = null
    status_lbl = null
    mfa_box = null
    mfa_entry = null
    mfa_ticket = null

    constructor(app_state, discord_rest, app_actions) {
        state = app_state
        rest = discord_rest
        actions = app_actions

        root = Gtk.Box.new(Gtk.Orientation.vertical, 0)
        root.set_halign(Gtk.Align.center)
        root.set_valign(Gtk.Align.center)
        root.set_hexpand(true)
        root.set_vexpand(true)

        local card = Gtk.Box.new(Gtk.Orientation.vertical, 14)
        card.add_css_class("login-card")
        card.set_size_request(440, -1)

        card.append(Icon.badge(72))
        local header = W.make_label("VDC", "vdc-wordmark")
        header.set_halign(Gtk.Align.center)
        card.append(header)

        local sub = W.make_label("Vibecoded Discord Client", "chat-header-topic")
        sub.set_halign(Gtk.Align.center)
        card.append(sub)

        local stack = Gtk.Stack.new()
        stack.set_transition_type(Gtk.StackTransitionType.slide_left_right)

        local switcher = Gtk.StackSwitcher.new()
        switcher.set_stack(stack)
        switcher.set_halign(Gtk.Align.center)
        card.append(switcher)

        local self = this
        local generation = 0

        // Optional token sign-in
        local token_page = Gtk.Box.new(Gtk.Orientation.vertical, 10)
        token_page.set_margin_top(6)

        local mode_row = Gtk.Box.new(Gtk.Orientation.horizontal, 12)
        local user_radio = Gtk.CheckButton.new_with_label("User Token")
        local bot_radio = Gtk.CheckButton.new_with_label("Bot Token")
        bot_radio.set_group(user_radio)
        if (state.config.auth_type == "bot") bot_radio.set_active(true)
        else user_radio.set_active(true)
        mode_row.append(user_radio)
        mode_row.append(bot_radio)
        token_page.append(mode_row)

        local token_entry = Gtk.PasswordEntry.new()
        token_entry.set_show_peek_icon(true)
        token_entry.set_property("placeholder-text", "Paste Discord User or Bot token...")
        token_page.append(token_entry)

        local save_chk = Gtk.CheckButton.new_with_label("Remember token in local SQLite database")
        save_chk.set_active(state.config.save_token)
        token_page.append(save_chk)

        local token_btn = Gtk.Button.new_with_label("Sign In with Token")
        token_btn.add_css_class("primary-btn")

        local do_token_login = function() {
            if (!token_btn.get_sensitive()) return
            local attempt = generation
            local tok = strip(token_entry.get_text())
            if (tok.len() < 10) {
                self.set_status("Please enter a valid Discord token.")
                return
            }
            local auth_type = bot_radio.get_active() ? "bot" : "user"
            self.state.config.save_token <- save_chk.get_active()
            self.set_status("Verifying token with Discord...")
            token_btn.set_sensitive(false)
            switcher.set_sensitive(false)

            local task = async function() {
                self.rest.set_auth(tok, auth_type)
                local me = await self.rest.get_me()
                if (generation != attempt) return
                if (me == null || !("id" in me)) {
                    throw "Invalid response from Discord /users/@me"
                }
                token_btn.set_sensitive(true)
                switcher.set_sensitive(true)
                self.set_status("")
                self.actions.connect_live(tok, auth_type)
            }
            task().catch(function(e) {
                if (generation != attempt) return
                token_btn.set_sensitive(true)
                switcher.set_sensitive(true)
                self.set_status("Login failed: " + e)
            })
        }
        token_btn.connect("clicked", do_token_login)
        token_entry.connect("activate", do_token_login)
        token_page.append(token_btn)

        // Email and password with optional 2FA
        local pass_page = Gtk.Box.new(Gtk.Orientation.vertical, 10)
        pass_page.set_margin_top(6)

        local email_entry = Gtk.Entry.new()
        email_entry.set_placeholder_text("Email or phone number")
        pass_page.append(email_entry)

        local pw_entry = Gtk.PasswordEntry.new()
        pw_entry.set_show_peek_icon(true)
        pw_entry.set_property("placeholder-text", "Password")
        pass_page.append(pw_entry)
        email_entry.connect("activate", function() { pw_entry.grab_focus() })

        local pass_save_chk = Gtk.CheckButton.new_with_label("Stay signed in on this device")
        pass_save_chk.set_tooltip_text("Save the session token in the local SQLite database")
        pass_save_chk.set_active(state.config.save_token)
        pass_page.append(pass_save_chk)

        local login_btn = Gtk.Button.new_with_label("Sign In")
        login_btn.add_css_class("primary-btn")

        // Show the authenticator step in place of the password fields.
        mfa_box = Gtk.Box.new(Gtk.Orientation.vertical, 8)
        mfa_box.set_visible(false)
        mfa_box.append(W.make_label("Two-Factor Authentication Code", "member-group-title"))
        mfa_entry = Gtk.Entry.new()
        mfa_entry.set_input_purpose(Gtk.InputPurpose.digits)
        mfa_entry.set_placeholder_text("6-digit authenticator code")
        mfa_box.append(mfa_entry)

        local mfa_btn = Gtk.Button.new_with_label("Verify 2FA Code")
        mfa_btn.add_css_class("primary-btn")
        local back = Gtk.Button.new_with_label("Back to sign in")
        local set_challenge = function(ticket) {
            self.mfa_ticket = ticket
            self.mfa_entry.set_text("")
            pw_entry.set_text("")
            foreach (field in [email_entry, pw_entry, pass_save_chk, login_btn])
                field.set_visible(ticket == null)
            self.mfa_box.set_visible(ticket != null)
            switcher.set_sensitive(ticket == null)
            if (ticket != null) self.mfa_entry.grab_focus()
        }
        back.connect("clicked", function() {
            set_challenge(null)
            self.set_status("")
            pw_entry.grab_focus()
        })
        local do_mfa = function() {
            if (!mfa_btn.get_sensitive() || self.mfa_ticket == null) return
            local attempt = generation
            local code = strip(self.mfa_entry.get_text())
            local valid = code.len() == 6
            foreach (c in code) if (c < '0' || c > '9') valid = false
            if (!valid) {
                self.set_status("Enter your 6-digit 2FA code.")
                return
            }
            self.set_status("Verifying 2FA code...")
            self.mfa_entry.set_text("")
            mfa_btn.set_sensitive(false)
            back.set_sensitive(false)
            local task = async function() {
                local res = await self.rest.submit_mfa_totp(self.mfa_ticket, code)
                if (generation != attempt) return
                mfa_btn.set_sensitive(true)
                back.set_sensitive(true)
                if (typeof(res) == "table" && "token" in res && res.token != null && res.token != "") {
                    self.state.config.save_token <- pass_save_chk.get_active()
                    set_challenge(null)
                    self.set_status("")
                    self.actions.connect_live(res.token, "user")
                } else {
                    self.set_status("2FA verification did not return a token.")
                }
            }
            task().catch(function(e) {
                if (generation != attempt) return
                mfa_btn.set_sensitive(true)
                back.set_sensitive(true)
                self.mfa_entry.grab_focus()
                self.set_status("2FA failed: " + e)
            })
        }
        mfa_btn.connect("clicked", do_mfa)
        mfa_entry.connect("activate", do_mfa)
        mfa_box.append(mfa_btn)
        mfa_box.append(back)

        local do_pass_login = function() {
            if (!login_btn.get_sensitive() || self.mfa_ticket != null) return
            local attempt = generation
            local email = strip(email_entry.get_text())
            local pw = pw_entry.get_text()
            if (email.len() == 0 || pw.len() == 0) {
                self.set_status("Please enter both email and password.")
                return
            }
            self.set_status("Signing in...")
            login_btn.set_sensitive(false)
            switcher.set_sensitive(false)
            local task = async function() {
                local res = await self.rest.login_password(email, pw)
                if (generation != attempt) return
                login_btn.set_sensitive(true)
                switcher.set_sensitive(true)
                if (typeof(res) == "table") {
                    if ("captcha_key" in res) {
                        self.set_status("Discord requires a CAPTCHA. Please sign in using the official Discord app.")
                        return
                    }
                    if (res.get("mfa", false) == true) {
                        if (!res.get("totp", true) || !res.get("ticket", null)) {
                            self.set_status("This verification method needs the official Discord app.")
                            return
                        }
                        set_challenge(res.ticket)
                        self.set_status("")
                        return
                    }
                    if ("token" in res && res.token != null && res.token != "") {
                        self.state.config.save_token <- pass_save_chk.get_active()
                        self.set_status("")
                        self.actions.connect_live(res.token, "user")
                        return
                    }
                }
                self.set_status("Login did not return a session token.")
            }
            task().catch(function(e) {
                if (generation != attempt) return
                login_btn.set_sensitive(true)
                switcher.set_sensitive(true)
                self.set_status("Login failed: " + e)
            })
        }
        login_btn.connect("clicked", do_pass_login)
        pw_entry.connect("activate", do_pass_login)

        pass_page.append(login_btn)
        pass_page.append(mfa_box)

        stack.add_titled(pass_page, "password", "Email & Password")
        stack.add_titled(token_page, "token", "Token")
        card.append(stack)

        status_lbl = W.make_label("", "chat-header-topic")
        status_lbl.set_wrap(true)
        status_lbl.set_max_width_chars(46)
        status_lbl.set_halign(Gtk.Align.center)
        card.append(status_lbl)

        root.append(card)

        // The same form is reused after sign-out and when switching accounts.
        reset_form = function(message = "") {
            generation++
            stack.set_visible_child_name("password")
            set_challenge(null)
            foreach (btn in [login_btn, token_btn, mfa_btn, back]) btn.set_sensitive(true)
            email_entry.set_text("")
            token_entry.set_text("")
            pass_save_chk.set_active(self.state.config.save_token)
            save_chk.set_active(self.state.config.save_token)
            self.set_status(message)
        }
        root.connect("map", function() {
            if (stack.get_visible_child_name() == "password" && !self.mfa_box.get_visible())
                email_entry.grab_focus()
        })
    }

    function set_status(text) {
        status_lbl.set_label(text != null ? text : "")
    }
}

return {
    LoginView = LoginView,
}

"""Own a single user-selected screen source for the lifetime of a Go Live call."""
import asyncio
import os
import sys

import gi
from gi.repository import Gio, GLib


class ScreenError(Exception):
    pass


async def portal_request(begin, finish, *args):
    """Run libportal's async APIs without blocking the voice worker."""
    cancel = Gio.Cancellable()
    result = asyncio.get_running_loop().create_future()

    def complete(obj, response, data):
        try:
            value = finish(response)
            if not result.done():
                result.set_result(value)
        except GLib.Error as error:
            if not result.done():
                result.set_exception(error)

    begin(*args, cancel, complete, None)
    try:
        return await result
    finally:
        cancel.cancel()


async def dispatch_portal():
    context = GLib.MainContext.default()
    while True:
        while context.pending():
            context.iteration(False)
        await asyncio.sleep(.02)


class ScreenCast:
    def __init__(self):
        self.session = self.portal = self.dispatch = None
        self.fd = -1
        self.closed = asyncio.Event()

    async def select(self):
        if sys.platform == "win32":
            return "d3d11screencapturesrc show-cursor=true ! d3d11download ! video/x-raw"
        if not os.environ.get("WAYLAND_DISPLAY") and os.environ.get("XDG_SESSION_TYPE") != "wayland":
            if os.environ.get("DISPLAY"):
                return "ximagesrc use-damage=false show-pointer=true"
            raise ScreenError("No desktop display found")

        try:
            gi.require_version("Xdp", "1.0")
            from gi.repository import Xdp
        except (ValueError, ImportError) as exc:
            raise ScreenError("Screen sharing needs gir1.2-xdp-1.0") from exc

        self.dispatch = asyncio.create_task(dispatch_portal())
        try:
            self.portal = Xdp.Portal.new()
            self.session = await portal_request(
                self.portal.create_screencast_session, self.portal.create_screencast_session_finish,
                Xdp.OutputType.MONITOR | Xdp.OutputType.WINDOW, Xdp.ScreencastFlags.NONE,
                Xdp.CursorMode.EMBEDDED, Xdp.PersistMode.NONE, None)
            self.session.connect("closed", lambda *_: self.closed.set())
            await portal_request(self.session.start, self.session.start_finish, None)
            streams = self.session.get_streams()
            if not streams or not streams.unpack():
                raise ScreenError("No screen selected")
            node, _ = streams.unpack()[0]
            self.fd = self.session.open_pipewire_remote()
            if self.fd < 0:
                raise ScreenError("Could not open the selected PipeWire stream")
            return (f"pipewiresrc fd={self.fd} path={int(node)} do-timestamp=true "
                    "always-copy=true keepalive-time=100")
        except GLib.Error as error:
            if error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.CANCELLED):
                raise ScreenError("Screen selection cancelled") from error
            raise ScreenError("Desktop screen picker unavailable or permission denied") from error

    async def close(self):
        if self.session is not None and not self.closed.is_set():
            self.session.close()
        if self.fd >= 0:
            os.close(self.fd)
            self.fd = -1
        if self.dispatch:
            self.dispatch.cancel()
            await asyncio.gather(self.dispatch, return_exceptions=True)
        self.session = self.portal = self.dispatch = None

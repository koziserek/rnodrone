#!/usr/bin/env python3
"""The whole chain on one computer: the RNode tool, the bay link, the
module's messaging code, and the Python reference implementation.

  tool (Lua, tool_driver.lua)
    | CRSF frames, as EdgeTX hands them to a script
  module program (firmware tests/interop, "bay" mode): the module's link
    service and LxmfNode.h on the on-device Reticulum stack
    | UDP on 127.0.0.1 in place of the radio
  Reticulum and LXMF of the reference implementation, in this script

This script presses the tool's keys and reads its screen, and checks what
the reference receives and what the tool shows.

Usage: chain_test.py <module program> <lua> <path to edgetx/>
Needs the Python packages rns and lxmf. Exit code 0 if every check passed.
"""
import os, subprocess, sys, tempfile, time

import RNS
import LXMF
from RNS.vendor import umsgpack

PY_PORT, CPP_PORT = 14262, 14263

results = []
def check(ok, what):
    results.append((bool(ok), what))
    print(("ok    " if ok else "FAIL  ") + what, flush=True)


class Tool:
    """The tool, operated through tool_driver.lua."""
    def __init__(self, lua, root, cmd, reply, log):
        self.proc = subprocess.Popen([lua, os.path.join(root, "tests", "chain", "tool_driver.lua"), root, cmd, reply],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log, text=True, bufsize=1)
        self.page, self.view, self.focus, self.log = 0, "", 0, log

    def do(self, command):
        """Returns the screen lines the command printed."""
        self.proc.stdin.write(command + "\n"); self.proc.stdin.flush()
        lines = []
        while True:
            line = self.proc.stdout.readline()
            if not line: raise RuntimeError("the tool stopped at: " + command)
            line = line.rstrip("\n")
            if line.startswith("T "): lines.append(line[2:]); continue
            if line.startswith("err"): raise RuntimeError(command + ": " + line)
            _, page, self.view, focus = line.split()
            self.page, self.focus = int(page), int(focus)
            return lines

    def key(self, *names):
        for n in names: self.do("key " + n)

    def screen(self):
        return self.do("screen")

    def shows(self, text):
        return any(text in line for line in self.screen())

    def until(self, cond, seconds=40.0):
        """Lets the tool and the module run until cond() holds."""
        end = time.time() + seconds
        while time.time() < end:
            v = cond()
            if v: return v
            self.do("run 10")
        return cond()

    def until_shows(self, text, seconds=40.0):
        return self.until(lambda: self.shows(text), seconds)

    def quit(self):
        try:
            self.proc.stdin.write("quit\n"); self.proc.stdin.flush()
            self.proc.wait(5)
        except Exception:
            self.proc.kill()


def main():
    program, lua, root = os.path.abspath(sys.argv[1]), sys.argv[2], os.path.abspath(sys.argv[3])
    tmp = tempfile.mkdtemp(prefix="rnode_chain_")
    config_dir, module_dir = os.path.join(tmp, "rns"), os.path.join(tmp, "module")
    os.makedirs(os.path.join(config_dir, "storage", "resources")); os.makedirs(module_dir)
    with open(os.path.join(config_dir, "config"), "w") as f:
        f.write(f"""
[reticulum]
  enable_transport = No
  share_instance = No
  panic_on_interface_error = No
[logging]
  loglevel = 3
[interfaces]
  [[UDPInterop]]
    type = UDPInterface
    interface_enabled = True
    listen_ip = 127.0.0.1
    listen_port = {PY_PORT}
    forward_ip = 127.0.0.1
    forward_port = {CPP_PORT}
""")
    print("working directory:", tmp, flush=True)
    RNS.Reticulum(config_dir)
    router = LXMF.LXMRouter(identity=RNS.Identity(), storagepath=os.path.join(tmp, "lxmf"), name="PyNode")
    me = router.register_delivery_identity(RNS.Identity(), display_name="PyPeer")
    received = []
    router.register_delivery_callback(lambda lxm: received.append(lxm))

    # The tool does not show the module's address: learn it from its announce
    class Heard:
        aspect_filter = "lxmf.delivery"
        hashes = []
        def received_announce(self, destination_hash, announced_identity, app_data):
            if destination_hash != me.hash: Heard.hashes.append(destination_hash)
    RNS.Transport.register_announce_handler(Heard())

    cmd, reply = os.path.join(tmp, "cmd"), os.path.join(tmp, "reply")
    os.mkfifo(cmd); os.mkfifo(reply)
    log = open(os.path.join(tmp, "module.log"), "w")
    module = subprocess.Popen([program, "bay", cmd, reply], cwd=module_dir, stdout=log, stderr=subprocess.STDOUT)
    tool = Tool(lua, root, cmd, reply, open(os.path.join(tmp, "tool.log"), "w"))
    try:
        run(tool, router, me, received, Heard)
    except Exception as e:
        check(False, "run stopped: %s" % e)
    tool.quit()
    try: module.wait(5)
    except Exception: module.kill()
    failed = [w for ok, w in results if not ok]
    print("%d checks, %d failures (logs in %s)" % (len(results), len(failed), tmp), flush=True)
    os._exit(1 if failed else 0)


def run(tool, router, me, received, Heard):
    # ---- Status page ---------------------------------------------------------------
    check(tool.until_shows("Firmware", 30), "tool finds the module (Status page)")
    check(tool.shows("Messaging") and tool.shows("Ready"), "Status page: messaging ready")

    # ---- Messages page: announce, and see the reference as a recipient ----------------
    tool.key("PREV_PAGE")
    check(tool.until_shows("[ New message ]"), "Messages page")
    tool.do("focus 1"); tool.key("ENTER")
    check(tool.view == "peers" and tool.shows("Announce this node"), "recipient list")
    tool.key("ENTER")                      # Announce this node
    check(tool.until(lambda: Heard.hashes), "reference hears the announce made from the tool")
    if not Heard.hashes: return
    node_hash = Heard.hashes[0]
    app_data = RNS.Identity.recall_app_data(node_hash)
    check(LXMF.display_name_from_app_data(app_data) == "RNode", "announced name is the module's")
    node = RNS.Destination(RNS.Identity.recall(node_hash), RNS.Destination.OUT, RNS.Destination.SINGLE, "lxmf", "delivery")

    router.announce(me.hash)
    check(tool.until_shows("PyPeer"), "tool lists the reference as a recipient, by name")

    # ---- Tool to reference: a short message --------------------------------------------
    def write(text, what, first_note):
        before = len(received)
        tool.do("focus 2"); tool.key("ENTER")
        check(tool.view == "write" and tool.shows("To PyPeer"), what + ": writing to PyPeer")
        tool.do("type " + text)
        tool.do("send")
        check(tool.until_shows(first_note), what + ": tool shows \"%s\"" % first_note)
        check(tool.until(lambda: len(received) > before), what + ": reference receives it")
        if len(received) > before:
            lxm = received[-1]
            check(lxm.content == text.encode() and lxm.source_hash == node_hash and lxm.signature_validated,
                  what + ": text, sender, signature")
        check(tool.until_shows("Delivered to PyPeer"), what + ": tool shows \"Delivered to PyPeer\"")

    write("hello from the v12", "short message", "Sent to PyPeer")

    # ---- Reference to tool ---------------------------------------------------------------
    lxm = LXMF.LXMessage(node, me, "Hoi from the reference!", desired_method=LXMF.LXMessage.OPPORTUNISTIC)
    router.handle_outbound(lxm)
    check(tool.until_shows("(1 new)"), "tool shows one new message in its title")
    check(tool.view == "list" and tool.shows("* PyPeer"), "inbox lists it as unread, by the sender's name")
    tool.do("focus 3"); tool.key("ENTER")
    check(tool.until_shows("Hoi from the reference!", 15) and tool.shows("From PyPeer") and tool.shows("verified"),
          "message opened: text, sender, verified")
    check(lxm.state == LXMF.LXMessage.DELIVERED, "reference sees it delivered")

    # Reply from the open message
    before = len(received)
    tool.key("ENTER")
    check(tool.view == "write", "reply opens the write view")
    tool.do("type merci!"); tool.do("send")
    check(tool.until(lambda: len(received) > before) and received[-1].content == b"merci!", "reference receives the reply")
    tool.until_shows("Delivered to PyPeer")

    # ---- Tool to reference: a long message ------------------------------------------------
    tool.do("focus 1"); tool.key("ENTER")
    check(tool.until_shows("PyPeer"), "recipient list again")
    write("a long message typed on the radio. " * 9, "long message", "Sending to PyPeer")     # 315 characters

    # ---- Fetching from the reference as a propagation node ---------------------------------
    router.enable_propagation()
    m = LXMF.LXMessage(node, me, "left at the node for you", desired_method=LXMF.LXMessage.PROPAGATED)
    m.pack()
    router.lxmf_propagation(umsgpack.unpackb(m.propagation_packed)[1][0], stamp_value=0, stamp_data=bytes(32))
    router.propagation_destination.announce(app_data=router.get_propagation_node_app_data())
    tool.do("focus 2")
    check(tool.shows("[ Fetch from a node ]"), "no node chosen yet")
    tool.key("ENTER")
    check(tool.view == "nodes" and tool.until_shows("PyNode"), "tool lists the reference as a propagation node, by name")
    tool.do("focus 2"); tool.key("ENTER")
    check(tool.until_shows("Fetching from PyNode from now on"), "node chosen")
    tool.do("focus 1"); tool.key("ENTER")
    check(tool.until_shows("Fetched 1", 60), "tool shows \"Fetched 1\"")
    tool.key("EXIT")
    check(tool.until_shows("[ Fetch from PyNode ]"), "fetch row names the node")
    check(tool.until_shows("(1 new)"), "fetched message counted as new")
    tool.do("focus 3"); tool.key("ENTER")
    check(tool.until_shows("left at the node for you", 15) and tool.shows("verified"), "fetched message opened: text, verified")
    check(tool.until(lambda: len(router.propagation_entries) == 0, 15), "the node deleted the fetched message")
    tool.key("EXIT")


if __name__ == "__main__":
    main()

# Networking: discovery, hotspots and troubleshooting

How Way2Go finds other devices, what it does on PCs and phones with several networks, why some
networks keep devices apart, and what to try when a device does not show up. The wire format of
hellos and transfers is in [protocol.md](protocol.md); the cryptography is in
[crypto.md](crypto.md).

Everything on this page stays on the local network. Way2Go contacts the internet only to look up the
newest version number, and only if you turn on **Check for new versions** or press **Check now**
([details](app-storage.md#update-checks)). Without internet that check simply fails; nothing else
depends on it.

## How discovery works

1. **Hellos.** While the app is open, each device multicasts a small signed JSON hello to
   `224.0.0.168`, UDP port `52020`, every 5 seconds, and answers hellos it hears with a unicast
   reply. A device that is not heard from for 16 seconds leaves the list. Hellos are hints only:
   nothing is trusted until the post-quantum secure channel proves the device's identity.
2. **Every network at once.** One UDP socket listens on all interfaces. Discovery joins the
   multicast group on each usable IPv4 interface and sends each announcement once per interface,
   so a PC with both Ethernet and Wi-Fi, or a phone that is both on Wi-Fi and running a hotspot,
   is found on each of them.
3. **Networks that come and go.** Every 3 seconds discovery reads the interface list again. When
   it changes (a hotspot turned on, the Wi-Fi switching networks, a cable plugged in), it leaves the
   group on interfaces that went away, joins it on new ones and announces straight away. No
   restart is needed.
4. **Fallbacks.** If multicast is blocked, the app scans the local network over TCP (below), and a
   device can always be reached by its QR code or typed IP address.

### Which interfaces are used

Used: Wi-Fi, Ethernet, USB tethering, and the address of a hotspot the device itself is running:
`192.168.137.1` for Windows Mobile Hotspot, and the `ap0`, `wlan1`, `swlan0` or similar interface
of an Android hotspot (the name depends on the phone maker; Way2Go goes by the address, not the
name). On Android these come from `getifaddrs`, which still returns IPv4 addresses to apps
targeting recent Android versions (only MAC addresses were hidden in Android 11).

Skipped:

- loopback and link-local (`169.254.x.x`) addresses, and interfaces that are down;
- mobile data (`rmnet*`, `ccmni*`, `seth_*`, `wwan*`, `pdp*`, the `v4-*`/`clat*` translator and
  Windows "Cellular" adapters), VPNs and other point-to-point tunnels (`tun*`, `wg*`, `ppp*`,
  `ipsec*`): nearby devices are never behind them, and hellos there could cost mobile data. On Windows, some VPN
  programs use an adapter that looks like an ordinary network card; Way2Go may then treat the VPN as one more
  local network;
- for pairing codes and the scan, virtual machine and container adapters (VirtualBox, Hyper-V,
  WSL, VMware, Parallels, Docker), unless they are all there is. Discovery still multicasts on
  them, so an emulator on the same PC can be found.

At most 16 interfaces are used, real networks first, so a PC with dozens of virtual adapters does
a bounded amount of work.

### Limits that keep discovery safe on a shared network

Every datagram is treated as hostile. In order, before any expensive work:

| Check | Limit |
| --- | --- |
| Size | 64 to 1,472 bytes (one unfragmented UDP payload); a real hello is 500 to 950 bytes |
| Shape | must start with `{` |
| Own hellos | dropped by comparing bytes, before parsing |
| Per source IP | burst of 8 datagrams, then 4 per second; up to 1,024 addresses tracked |
| Signature | Ed25519 over the canonical hello, as in v0.1.0 |
| Replies | only to private, link-local, loopback or same-network addresses; at most one per second per IP and 16 per second in total, so replayed hellos with forged sources cannot turn a device into a reflector |
| "Update Way2Go" notices | once a minute per IP |
| Device list | at most 256 devices; a full list keeps the devices it has |

The hello format is unchanged from v0.1.0, so v0.1.0 and v0.2 devices find each other.

## Hidden mode

A hidden device looks for others without saying that it is there itself. It listens for hellos, so it
still lists the devices that announce themselves, but it sends none: no announcements, no replies, no
hello to a typed address, and none of the secure checks that settle who owns a fingerprint, since
two forged hellos would be enough to provoke one. It does not scan either, and a scan that is
running stops.

| | In view | Hidden |
| --- | --- | --- |
| Hears others and lists them | yes | yes, if they announce themselves |
| Is listed by others | yes | no; those that saw it before drop it after 16 seconds |
| Answers scans and typed addresses | everyone nearby | only trusted devices |
| Can send | yes | yes; the device it sends to learns who it is |
| Can receive | from everyone nearby | from trusted devices that know its address, and from anyone while its QR code is on the screen |

Anyone else who connects is cut off before the device says who it is
([how](crypto.md#hidden-devices)); to them it looks as if the connection failed. That includes devices
with Way2Go 0.1, which are otherwise told to update.

**When it is switched on.** It counts at once for everything new. A device with a transfer running, or
with a question on this device's screen, can finish: it knows who this is, and may open more
connections until then. For 3 minutes after that it can still ask how that transfer ended, in case the
last answer got lost, and is told if its question was declined; for anything else, such as a scan or a
new offer, it is a stranger at once. Every other connection of a stranger that is still open is cut off at its
next request, or after 20 idle seconds. Whoever scanned the QR code but has not started to send is a
stranger again when the code leaves the screen. **When it is switched off**, the device announces itself
straight away. Turning receiving off and on, or restarting the app, changes nothing.

**Hidden does not mean undetectable:**

- The device still has an address on the network, and its operating system may announce a name of its own
  (DHCP, mDNS). Someone who saw Way2Go there before can guess that the same address is the same device.
- The TCP port is open and answers with Way2Go's TLS handshake, so a port scan can tell that some
  Way2Go device is there, but not which one.
- To hear hellos, it stays in the multicast group. The operating system reports that to the network
  (IGMP, to `224.0.0.22`), which again shows Way2Go but not whose.
- While the QR code is on the screen, everyone on the network who connects gets an answer.
- If a forger announces a device's fingerprint before the real one does, the hidden device cannot check
  and keeps the forger in its list until it falls silent. Sending to it fails, because it cannot prove the
  fingerprint, but it does learn who tried.
- [Sharing with a browser](#sharing-with-a-browser) opens its own port as usual. Its page shows this
  device's name only to someone who has the code.

Text is sent and received like files, so all of this holds for it too. On the command line,
`way2go-cli receive --visible-to <fingerprint>` receives hidden from everyone but that device.

## The subnet scan

When nobody answers hellos within a few seconds, the app connects to each address of its local
networks over TCP with the full secure handshake. How much is scanned depends on the network:

| Network | Scanned |
| --- | --- |
| /24 to /30 (home Wi-Fi, phone and PC hotspots) | every host address |
| /31, /32 | the one other address, or nothing |
| /16 to /23 | the device's own /24 (253 addresses) |
| larger than /16 | nothing: these are carrier or corporate networks |

A scan probes at most 1,024 addresses, 64 at a time, 3 seconds each, so a /24 takes at most about
12 seconds, whatever answers.

## Hotspots

A phone hotspot is a small local network of its own, so Way2Go works over it with mobile data off:

- between the phone running the hotspot and a device connected to it, in either direction;
- between two devices connected to the same hotspot, unless the hotspot keeps them apart (see
  client isolation below; most phone hotspots do not).

Turning the hotspot on, or joining it, after Way2Go is already open is fine: discovery picks up the
new network within about 3 seconds.

Android drops incoming multicast to apps unless they hold a multicast lock; the app takes one while
it is in the foreground.

## Android 17: the local network permission

From Android 17 on, an app that targets it may reach the local network only if the user allows it
(`ACCESS_LOCAL_NETWORK`, shown as **Nearby devices** in the Android settings). This covers all of
Way2Go: hellos, the scan, sending and receiving. Android 16 and older have no such permission, and
nothing is asked there.

- **When it is asked.** Right after the first-start guide, which says why. Later, only when the user
  taps **Allow access** on the home screen, enters an address or scans a pairing code. After an
  update from a version without the permission, the home screen shows the card first. Android shows
  one question at a time, so this one never lies on top of those about the camera or notifications.
- **While it is missing.** The home screen says so on a card that stays, instead of its guesses about
  the network. If Android will not ask again, the button opens its settings. The automatic scan
  does not run.
- **What the core sees.** Sending a hello fails with `EPERM`, received packets are dropped without a
  word, and connections time out (10 seconds). None of it is retried faster than usual: a hello every
  5 seconds, and a pause of 0.1 seconds after repeated receive errors.
- **Once it is granted**, also in the settings, Way2Go announces itself at once and scans if nobody
  answers within 4 seconds. The sockets stay the same: Android filters packets, not sockets. When
  the user takes the permission away, Android ends the app.

## Windows: Public networks

Windows treats every new network as **Public**, including phone hotspots. The firewall rule the
installer added (up to 0.3.0) allows Way2Go on **Private** networks only, so on a Public network other devices
cannot connect to the PC: the PC can still send, but receiving fails, and other devices may not
find it. (The portable build adds no rule: Windows asks the first time Way2Go starts listening, and
the answer covers only the network types ticked then.)

If that Windows prompt is cancelled, Windows adds rules that **block** the program, and it does not
ask again. Block rules win over allow rules. Rules belong to the program's location, so moving
`way2go.exe` to another folder starts over.

The app checks this itself on Windows. It reads which category each network has (Network List
Manager) and which inbound rules apply to `way2go.exe` (Windows Firewall API), in-process and
read-only. It never changes the firewall, needs no administrator rights and starts no PowerShell or
`netsh` process. It looks only at networks that a real adapter is on: the Hyper-V "Default Switch"
used by WSL is always an "Unidentified network" set to Public, and it is ignored. Rules it cannot
judge, such as ones for certain addresses only, never cause a hint. A firewall from another vendor
is not checked.

When the PC cannot receive, the home screen shows the steps for the actual cause, with a button that
opens the right page of Windows Settings:

| Cause | What the hint says to do |
| --- | --- |
| Way2Go is allowed on Private networks only, and this one is Public | If it is your own Wi-Fi or hotspot, set the network to Private: **Settings > Network & internet > Wi-Fi** (or Ethernet) **> the network's properties > Network profile type > Private network** |
| Way2Go is not allowed on this kind of network, or a rule blocks it | **Windows Security > Firewall & network protection > Allow an app through firewall > Change settings**, then tick Way2Go and the box for this kind of network. If it is not listed, **Allow another app** and pick `way2go.exe` |
| The firewall blocks all incoming connections | Untick that box under **Windows Security > Firewall & network protection >** the active network |

The hint goes away within 15 seconds, or as soon as you switch back to Way2Go. Allowing Way2Go on
Public networks also makes it reachable on cafe and airport Wi-Fi; it still asks before it accepts
anything, but setting your own hotspot to Private is the tighter choice.

## Sharing with a browser

While you share files with a browser, Way2Go also listens on TCP port `52021`, or on another free port
if that one is taken; the address on the screen has the right one. The port closes when sharing ends.
It answers over IPv4 and only to nearby addresses, like transfers do. Both devices must be on the same
Wi-Fi or hotspot, and client isolation (below) blocks browsers too.

On Windows no extra firewall rule is needed. The rule from the installer (up to 0.3.0), and the one
Windows makes when you allow Way2Go in its prompt, are for the program and not for a port. They cover
the page wherever they cover receiving, and so the screen shows the same hints as above when the
firewall is in the way. If you wrote a rule of your own for port 52020 only, add 52021.

Opening `http://` instead of `https://` leads to the right address. A browser that says "connection
refused" or keeps loading, with no warning first, did not reach this device: check the network and
the firewall.

The command line tool does the same: `way2go-cli share photo.jpg Trip/`.

## Client isolation

Many guest networks, public hotspots, mesh systems and some routers keep wireless devices from
reaching each other ("client isolation", "AP isolation", "guest mode"). Each device can reach the
internet, but not the others. Some such networks also drop multicast; some let multicast through
but block direct connections, so a device shows up in the list but sending to it fails.

One device cannot detect this for certain, so the app only suggests it, with cheap heuristics:

- the device list has stayed empty for 20 seconds, by which time hellos and the automatic scan
  have both had their chance;
- a send to a device in the list failed before the secure channel came up ("unreachable").

It then says:

> Your network may block devices from reaching each other (client isolation). Try a phone hotspot,
> or pair with the QR code.

Pairing with the QR code helps when only multicast is blocked. When direct connections are blocked
too, only another network helps: a phone hotspot, or a home network without a guest mode.

## Troubleshooting

1. Open Way2Go on both devices, and keep it in the foreground on the phone. Check that the one you
   are looking for is not [hidden](#hidden-mode).
2. Check both devices are on the same Wi-Fi network or hotspot, not a guest network. One device
   may run the hotspot and the other join it.
3. On a Windows PC, set the network to Private (see above). This is the most common reason a PC
   can send but not receive.
4. Pull down on the device list (or press Refresh) to announce and scan again.
5. Pair with the QR code, or type the other device's IP address (shown under Pair with a QR code).
6. If it still fails, the network probably uses client isolation: turn on the hotspot on one of the
   phones and connect the other device to it. Mobile data can stay off.
7. VPN apps that capture all traffic can block local connections too; pause them or allow local
   network access in their settings.

## IPv6: investigated, not implemented

Would link-local IPv6 (`fe80::/10`) discovery help on hotspots or isolated networks?

**What it would bring.** Every IPv6-capable interface has a link-local address without DHCP, so
devices could meet even where IPv4 addressing is broken. Android and Windows hotspots enable IPv6
link-local on their hotspot interfaces.

**Why it does not solve the real problems.**

- **Client isolation is enforced by the access point on layer 2**, by refusing to forward frames
  between wireless clients. It blocks IPv6 exactly like IPv4. (Where a router isolates only IPv4,
  that is a gap in its isolation, and relying on it would be fragile.)
- **Windows Public networks** block inbound IPv6 the same way, through the same firewall profile.
- **Hotspots always hand out IPv4.** Android and Windows hotspots run their own DHCPv4 server even
  when the phone's mobile network is IPv6-only, so IPv4 discovery already works there.

**What it would cost.**

- Link-local addresses need a zone (`fe80::1%wlan0`); every address in hellos, the device list,
  pairing codes (RFC 6874 zone IDs in URIs are poorly supported) and the transfer client would have
  to carry and validate one.
- A second socket per interface, IPv6 multicast (`ff02::` group, MLD joins) and its own rate
  limits; Android's multicast lock and Windows firewall rules would need IPv6 entries too.
- No subnet scan is possible on a /64, so IPv6 would help only where multicast works, which is
  where IPv4 multicast already works.
- v0.1.0 devices listen on IPv4 only.

**Conclusion.** No measurable gain for hotspots or isolation for a sizeable new attack surface and
code size. Revisit only if a common network appears that gives devices IPv6 but no usable IPv4.

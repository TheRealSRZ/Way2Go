import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../format.dart';
import '../network_help.dart';
import '../rust/api/network.dart' show WindowsFirewall;

/// Whether the guide is for a phone or tablet rather than a PC. Tests override it.
final guideOnAndroidProvider = Provider<bool>((ref) => Platform.isAndroid);

/// The pages of the guide, in order.
enum GuidePage { welcome, connect, code, permissions, send }

/// One page of the guide: a picture, a heading and a few points.
///
/// Button and menu names are the ones the app shows; keep them in step.
class GuidePageView extends ConsumerWidget {
  const GuidePageView({required this.page, super.key});

  final GuidePage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final android = ref.watch(guideOnAndroidProvider);
    return switch (page) {
      GuidePage.welcome => const _Page(
        picture: [
          _PictureIcon(Icons.computer),
          Way2GoLogo(size: 48),
          _PictureIcon(Icons.smartphone),
        ],
        title: 'Send files between your devices',
        intro:
            'Way2Go sends files straight from one device to the other, over the '
            'Wi-Fi or hotspot they share.',
        points: [
          _Point(
            Icons.cloud_off_outlined,
            'You need no internet connection and no account.',
          ),
          _Point(
            Icons.lock_outline,
            'Every transfer is encrypted, and your files never leave your '
            'network.',
          ),
          _Point(
            Icons.download_outlined,
            'Nothing is saved on a device until someone there chooses Accept.',
          ),
        ],
      ),
      GuidePage.connect => _Page(
        picture: const [
          _PictureIcon(Icons.computer),
          _PictureIcon(Icons.wifi, small: true),
          _PictureIcon(Icons.smartphone),
        ],
        title: 'Connect your devices',
        points: [
          const _Point(
            Icons.wifi,
            "Put both devices on the same Wi-Fi, or connect one to the other's "
            'hotspot.',
          ),
          const _Point(
            Icons.devices,
            'Open Way2Go on both and keep it open. They find each other on '
            'their own.',
          ),
          _Point(
            Icons.qr_code_2,
            android
                ? 'If a device does not show up, choose Pair with a QR code and '
                      'scan the code on the other device, or choose Enter IP '
                      'address.'
                : 'If a device does not show up, choose Pair with a QR code and '
                      'scan the code on this screen with your phone, or choose '
                      'Enter IP address.',
          ),
          const _Point(
            Icons.wifi_tethering,
            'Some guest networks keep devices apart. A phone hotspot usually '
            'works there.',
          ),
        ],
      ),
      GuidePage.code => const _Page(
        picture: [
          _PictureCode(Icons.computer),
          _PictureIcon(Icons.check_circle_outline, small: true),
          _PictureCode(Icons.smartphone),
        ],
        title: 'Check the code the first time',
        intro:
            'The first time you send to a device, both screens show a '
            'verification code. If they match, nobody is in between.',
        points: [
          _Point(
            Icons.check_circle_outline,
            'If both codes are the same, choose "Codes match, send" on the '
            'sending device.',
          ),
          _Point(
            Icons.cancel_outlined,
            'If they are different, choose "Cancel transfer". Nothing about '
            'your files has been sent yet.',
          ),
          _Point(
            Icons.verified_user_outlined,
            'To skip the code next time, choose "Codes match, trust this '
            'device".',
          ),
        ],
      ),
      GuidePage.permissions when android => const _Page(
        picture: [
          _PictureIcon(Icons.photo_camera_outlined),
          _PictureIcon(Icons.notifications_outlined),
        ],
        title: 'Two optional permissions',
        intro:
            'Android asks you about each one when Way2Go first needs it. '
            'Sending and receiving work without them.',
        points: [
          _Point(
            Icons.photo_camera_outlined,
            'The camera is only for scanning QR codes. You can also paste the '
            'link or enter an IP address.',
          ),
          _Point(
            Icons.notifications_outlined,
            'Notifications show progress, and tell you about an offer while '
            'Way2Go is not on screen.',
          ),
          _Point(
            Icons.settings_outlined,
            'You can change your answers later in the Android settings for '
            'Way2Go.',
          ),
        ],
      ),
      GuidePage.permissions => const _Page(
        picture: [
          _PictureIcon(Icons.smartphone),
          _PictureIcon(Icons.shield_outlined, small: true),
          _PictureIcon(Icons.computer),
        ],
        title: 'Let this PC receive files',
        points: [
          _Point(
            Icons.shield_outlined,
            'Windows Firewall may ask about Way2Go the first time it starts. '
            'Allow it.',
          ),
          _Point(
            Icons.block,
            'If you do not, this PC can send files but not receive them.',
          ),
        ],
        below: _FirewallStatus(),
      ),
      GuidePage.send => _Page(
        picture: [
          const _PictureIcon(Icons.insert_drive_file_outlined),
          const _PictureIcon(Icons.arrow_forward, small: true),
          _PictureIcon(android ? Icons.computer : Icons.smartphone),
        ],
        title: 'Send your first files',
        points: [
          _Point(
            Icons.touch_app_outlined,
            android
                ? 'Choose a device on the home screen, then choose your files.'
                : 'Choose a device on the home screen, then choose files or a '
                      'folder.',
          ),
          _Point(
            android ? Icons.share_outlined : Icons.upload_file,
            android
                ? 'Or start in another app: share files to Way2Go, then choose '
                      'a device.'
                : 'Or drag files onto the Way2Go window, then choose a device.',
          ),
          const _Point(
            Icons.download_outlined,
            'To receive, keep Way2Go open. You see who is sending, then choose '
            'Accept or Decline.',
          ),
          const _Point(
            Icons.help_outline,
            'You can open this guide again from Settings.',
          ),
        ],
      ),
    };
  }
}

/// The layout every page shares.
class _Page extends StatelessWidget {
  const _Page({
    required this.picture,
    required this.title,
    required this.points,
    this.intro,
    this.below,
  });

  /// Drawn in a row above the text. Says nothing the text does not, so screen readers skip it.
  final List<Widget> picture;
  final String title;
  final String? intro;
  final List<Widget> points;
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: Card.filled(
            margin: EdgeInsets.zero,
            color: theme.colorScheme.primaryContainer,
            child: SizedBox(
              height: 136,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(spacing: 24, children: picture),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Semantics(
          header: true,
          child: Text(title, style: theme.textTheme.headlineSmall),
        ),
        if (intro != null) ...[
          const SizedBox(height: 8),
          Text(intro!, style: theme.textTheme.bodyLarge),
        ],
        const SizedBox(height: 8),
        ...points,
        ?below,
      ],
    );
  }
}

class _Point extends StatelessWidget {
  const _Point(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: theme.colorScheme.primary),
          const SizedBox(width: 16),
          Expanded(child: Text(text, style: theme.textTheme.bodyLarge)),
        ],
      ),
    );
  }
}

class _PictureIcon extends StatelessWidget {
  const _PictureIcon(this.icon, {this.small = false});

  final IconData icon;
  final bool small;

  @override
  Widget build(BuildContext context) => Icon(
    icon,
    size: small ? 40 : 72,
    color: Theme.of(context).colorScheme.onPrimaryContainer,
  );
}

/// A device showing a verification code. The code is made up.
class _PictureCode extends StatelessWidget {
  const _PictureCode(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onPrimaryContainer;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 48, color: color),
        const SizedBox(height: 8),
        Text(
          groupCode('QWER5678TYUI'),
          // Part of the picture, which is scaled to fit as a whole.
          textScaler: TextScaler.noScaling,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontFamily: 'monospace', color: color),
        ),
      ],
    );
  }
}

/// What Windows Firewall does right now: the same hint as on the home screen when it is in the
/// way, otherwise what to know about new networks.
class _FirewallStatus extends ConsumerStatefulWidget {
  const _FirewallStatus();

  @override
  ConsumerState<_FirewallStatus> createState() => _FirewallStatusState();
}

class _FirewallStatusState extends ConsumerState<_FirewallStatus> {
  NetworkStatus? _status;
  late final Timer _recheck;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
    _recheck = Timer.periodic(networkRecheckInterval, (_) => _read());
    // Coming back from the firewall's question or from Windows Settings: look again.
    _lifecycle = AppLifecycleListener(onResume: _read);
  }

  @override
  void dispose() {
    _recheck.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    NetworkStatus? status;
    try {
      status = await ref.read(networkStatusReaderProvider)();
    } on Object {
      // Not knowing is fine: the page then shows the general advice.
      status = null;
    }
    if (mounted && status != _status) setState(() => _status = status);
  }

  @override
  Widget build(BuildContext context) {
    final blocked = chooseNetworkHints(
      status: _status,
      quietTooLong: false,
      sendCouldNotConnect: false,
    ).where((hint) => networkHintSettings(hint) != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (blocked.isEmpty)
          const _Point(
            Icons.wifi_tethering,
            'Windows counts new networks as Public, hotspots too. If this PC '
            'cannot receive on your own network, set that network to Private.',
          )
        else
          for (final hint in blocked)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: NetworkHintCard(hint: hint),
            ),
        if (_status?.windowsFirewall == WindowsFirewall.allows)
          const _Point(
            Icons.check_circle_outline,
            'Right now, Windows Firewall lets other devices send to this PC.',
          ),
      ],
    );
  }
}

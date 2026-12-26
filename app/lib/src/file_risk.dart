import 'l10n.dart';
import 'rust/api/types.dart';

/// The files of an offer with those that can run code first, the most deceptive ones on top. The
/// rest keep their order. An offer without such files comes back as it is.
List<TransferFile> riskyFirst(List<TransferFile> files) {
  if (!files.any((f) => f.risk != null)) return files;
  return [
    for (final risk in FileRisk.values)
      for (final f in files)
        if (f.risk == risk) f,
    for (final f in files)
      if (f.risk == null) f,
  ];
}

/// The words for one file in a list.
String riskMark(AppLocalizations l10n, FileRisk risk) => switch (risk) {
  FileRisk.disguised => l10n.riskMarkDisguised,
  FileRisk.program => l10n.riskMarkProgram,
  FileRisk.androidApp => l10n.riskMarkAndroidApp,
  FileRisk.macros => l10n.riskMarkMacros,
  FileRisk.diskImage => l10n.riskMarkDiskImage,
};

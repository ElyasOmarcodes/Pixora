import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../ui/widgets/pix_dialog.dart';

enum CloseChoice { save, discard }

/// Asked when leaving a project with changes: save, don't save, or cancel
/// (returns null).
Future<CloseChoice?> showCloseProjectDialog(BuildContext context) =>
    showPixDialog<CloseChoice>(
      context: context,
      builder: (context) {
        final l = AppLocalizations.of(context);
        return PixDialogCard(
          icon: Icons.save_as_rounded,
          title: l.closeProjectTitle,
          message: l.closeProjectBody,
          actions: [
            PixDialogButton(
              autofocus: true,
              icon: Icons.check_rounded,
              label: l.saveAndClose,
              onPressed: () => Navigator.pop(context, CloseChoice.save),
            ),
            PixDialogButton(
              kind: PixButtonKind.danger,
              icon: Icons.delete_sweep_rounded,
              label: l.dontSave,
              onPressed: () => Navigator.pop(context, CloseChoice.discard),
            ),
            PixDialogButton(
              kind: PixButtonKind.quiet,
              label: l.cancel,
              onPressed: () => Navigator.pop(context),
            ),
          ],
        );
      },
    );

/// Closing a smart object's nested editor: apply the changes to the object
/// (every linked instance), throw them away, or keep editing.
Future<CloseChoice?> showApplySmartDialog(BuildContext context) =>
    showPixDialog<CloseChoice>(
      context: context,
      builder: (context) {
        final l = AppLocalizations.of(context);
        return PixDialogCard(
          icon: Icons.filter_none_rounded,
          title: l.applyToSmartQuestion,
          message: l.smartLinkedNote,
          actions: [
            PixDialogButton(
              autofocus: true,
              icon: Icons.check_rounded,
              label: l.applyChanges,
              onPressed: () => Navigator.pop(context, CloseChoice.save),
            ),
            PixDialogButton(
              kind: PixButtonKind.danger,
              icon: Icons.undo_rounded,
              label: l.discardChanges,
              onPressed: () => Navigator.pop(context, CloseChoice.discard),
            ),
            PixDialogButton(
              kind: PixButtonKind.quiet,
              label: l.cancel,
              onPressed: () => Navigator.pop(context),
            ),
          ],
        );
      },
    );

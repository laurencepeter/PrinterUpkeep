import 'package:dio/dio.dart' show MultipartFile;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher_string.dart';
import '../core/api_client.dart';
import '../providers/providers.dart';

final _settingsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/settings');
  return (data as List).cast<Map<String, dynamic>>();
});

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(_settingsProvider);
    final auth = ref.watch(authProvider);
    final isAdmin = auth.user?.isAdmin == true;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Settings', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('My Account', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Text('Signed in as ${auth.user?.fullName} (${auth.user?.role})'),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  icon: const Icon(Icons.key),
                  label: const Text('Change password'),
                  onPressed: () => _changePasswordDialog(context, ref),
                ),
              ],
            ),
          ),
        ),
        if (isAdmin) ...[
          const SizedBox(height: 12),
          const _BrandingCard(),
          const SizedBox(height: 12),
          const _BackupCard(),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.history),
              title: const Text('Audit Log'),
              subtitle: const Text('Who accessed the system and who changed or deleted records'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go('/audit-log'),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('System Settings', style: Theme.of(context).textTheme.titleMedium),
                if (!isAdmin)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Only administrators can change system settings.'),
                  ),
                const SizedBox(height: 8),
                settings.when(
                  loading: () => const Center(child: CircularProgressIndicator()),
                  error: (e, _) => Text('$e'),
                  data: (items) => Column(
                    children: [
                      // Images are managed in "Requisition form branding" above.
                      for (final s in items.where((s) => s['is_image'] != true))
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('${s['key']}'),
                          subtitle: Text('${s['description'] ?? ''}'),
                          trailing: SizedBox(
                            width: 220,
                            child: Text('${s['value']}',
                                textAlign: TextAlign.right,
                                style: const TextStyle(fontWeight: FontWeight.w600)),
                          ),
                          onTap: isAdmin ? () => _editSetting(context, ref, s) : null,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _editSetting(BuildContext context, WidgetRef ref, Map<String, dynamic> setting) async {
    final controller = TextEditingController(text: '${setting['value']}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Edit ${setting['key']}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: '${setting['description'] ?? 'Value'}'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(apiProvider).put('/api/settings/${setting['key']}', body: {'value': controller.text});
      ref.invalidate(_settingsProvider);
    }
  }

  Future<void> _changePasswordDialog(BuildContext context, WidgetRef ref) async {
    final current = TextEditingController();
    final next = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Change Password'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: current,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Current password')),
            const SizedBox(height: 10),
            TextField(
                controller: next,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'New password (min 8 chars)')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Change')),
        ],
      ),
    );
    if (ok == true) {
      try {
        await ref.read(apiProvider).post('/api/auth/change-password', body: {
          'currentPassword': current.text,
          'newPassword': next.text,
        });
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('Password changed')));
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(ApiClient.errorMessage(e))));
        }
      }
    }
  }
}


// --- Requisition form branding ------------------------------------------------

class _BrandingSlot {
  const _BrandingSlot(this.slot, this.title, this.help, this.previewHeight);
  final String slot;
  final String title;
  final String help;
  final double previewHeight;
}

const _brandingSlots = [
  _BrandingSlot('logo', 'Coat of arms', 'Centred in the header of the first page.', 90),
  _BrandingSlot('banner', 'Header banner', 'Across the top of the first page. A wide image works best (about 6:1).', 70),
  _BrandingSlot('footer', 'Footer', 'At the bottom of every page, above the ticket number and page count.', 50),
];

class _BrandingCard extends ConsumerStatefulWidget {
  const _BrandingCard();

  @override
  ConsumerState<_BrandingCard> createState() => _BrandingCardState();
}

class _BrandingCardState extends ConsumerState<_BrandingCard> {
  int _version = 0; // bumps preview URLs after a change
  String? _busySlot;

  Future<void> _upload(_BrandingSlot slot) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg'],
      withData: true,
    );
    final file = result?.files.single;
    if (file == null || file.bytes == null) return;
    setState(() => _busySlot = slot.slot);
    try {
      await ref.read(apiProvider).upload(
            '/api/settings/branding/${slot.slot}',
            MultipartFile.fromBytes(file.bytes!, filename: file.name),
            method: 'PUT',
          );
      _snack('${slot.title} updated');
    } catch (e) {
      _snack(ApiClient.errorMessage(e));
    } finally {
      if (mounted) setState(() {
        _busySlot = null;
        _version++;
      });
    }
  }

  Future<void> _remove(_BrandingSlot slot) async {
    setState(() => _busySlot = slot.slot);
    try {
      await ref.read(apiProvider).delete('/api/settings/branding/${slot.slot}');
      _snack('${slot.title} removed');
    } catch (e) {
      _snack(ApiClient.errorMessage(e));
    } finally {
      if (mounted) setState(() {
        _busySlot = null;
        _version++;
      });
    }
  }

  void _snack(String msg) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.read(apiProvider);
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Requisition form branding', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text('PNG or JPEG, up to 2 MB. Every page also shows the ticket number and "Page X of Y".',
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 12),
            for (final slot in _brandingSlots)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: 260,
                      height: slot.previewHeight,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Image.network(
                        '${api.downloadUrl('/api/settings/branding/${slot.slot}')}&v=$_version',
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => Text('No image',
                            style: Theme.of(context).textTheme.bodySmall),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(slot.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                          Text(slot.help, style: Theme.of(context).textTheme.bodySmall),
                          const SizedBox(height: 6),
                          Wrap(spacing: 8, children: [
                            FilledButton.tonalIcon(
                              icon: _busySlot == slot.slot
                                  ? const SizedBox(
                                      width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                  : const Icon(Icons.upload, size: 18),
                              label: const Text('Upload'),
                              onPressed: _busySlot == null ? () => _upload(slot) : null,
                            ),
                            TextButton.icon(
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: const Text('Remove'),
                              onPressed: _busySlot == null ? () => _remove(slot) : null,
                            ),
                          ]),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// --- Backup & restore ----------------------------------------------------------

class _BackupCard extends ConsumerStatefulWidget {
  const _BackupCard();

  @override
  ConsumerState<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends ConsumerState<_BackupCard> {
  bool _restoring = false;

  Future<void> _restore() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
      withData: true,
    );
    final file = result?.files.single;
    if (file == null || file.bytes == null || !mounted) return;

    final confirm = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          icon: Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.error, size: 36),
          title: const Text('Replace ALL data?'),
          content: SizedBox(
            width: 440,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Restoring "${file.name}" deletes every ticket, printer, vendor, department, user and '
                  'log entry in this system and replaces them with the backup\'s contents. '
                  'Uploaded documents are restored and re-attached to their tickets.\n\n'
                  'You will be signed out afterwards. Download a backup of the current data first if you might need it.'),
              const SizedBox(height: 14),
              TextField(
                controller: confirm,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Type REPLACE to confirm'),
                onChanged: (_) => setDialog(() {}),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
              onPressed: confirm.text == 'REPLACE' ? () => Navigator.pop(context, true) : null,
              child: const Text('Restore'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;

    setState(() => _restoring = true);
    try {
      final summary = await ref.read(apiProvider).upload(
            '/api/backup/import',
            MultipartFile.fromBytes(file.bytes!, filename: file.name),
            fields: const {'confirm': 'REPLACE'},
            timeout: const Duration(minutes: 15),
          ) as Map<String, dynamic>;
      if (!mounted) return;
      final tables = (summary['tables'] as Map).cast<String, dynamic>();
      final files = (summary['files'] as Map).cast<String, dynamic>();
      final records = tables.values.fold<int>(0, (a, b) => a + ((b as num?)?.toInt() ?? 0));
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          icon: const Icon(Icons.check_circle_outline, color: Color(0xFF2E7D32), size: 36),
          title: const Text('Restore complete'),
          content: Text('Backup from ${summary['backup_created_at']}\n\n'
              '$records records restored across ${tables.length} tables.\n'
              '${files['restored']} documents restored'
              '${(files['missing'] as List).isEmpty ? '' : ', ${(files['missing'] as List).length} missing from the backup'}.\n\n'
              'Sign in again to continue.'),
          actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Sign in again'))],
        ),
      );
      await ref.read(authProvider.notifier).logout();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ApiClient.errorMessage(e))));
      }
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.read(apiProvider);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Backup & restore', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'The full backup is a ZIP of every record (users, printers, tickets and their history, '
              'vendors, departments, approvals, audit log, notifications, settings) plus every uploaded '
              'document, named by its unique ID. Restore it on a new server to move the whole system. '
              'It contains password hashes and documents: store it securely.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                icon: const Icon(Icons.archive_outlined),
                label: const Text('Download full backup (ZIP)'),
                onPressed: () => launchUrlString(api.downloadUrl('/api/backup/export?format=zip')),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.table_chart_outlined),
                label: const Text('Download all data (Excel)'),
                onPressed: () => launchUrlString(api.downloadUrl('/api/backup/export?format=xlsx')),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                icon: _restoring
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.settings_backup_restore),
                label: Text(_restoring ? 'Restoring…' : 'Restore from backup…'),
                onPressed: _restoring ? null : _restore,
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

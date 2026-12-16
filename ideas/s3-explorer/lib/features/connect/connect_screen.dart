import 'package:material_ui/material_ui.dart';

import '../../models/storage_profile.dart';
import 'app_controller.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _endpoint = TextEditingController();
  final TextEditingController _region = TextEditingController(text: 'us-east-1');
  final TextEditingController _accessKey = TextEditingController();
  final TextEditingController _secret = TextEditingController();
  bool _pathStyle = true;
  bool _obscureSecret = true;
  int? _editingId;

  @override
  void dispose() {
    _name.dispose();
    _endpoint.dispose();
    _region.dispose();
    _accessKey.dispose();
    _secret.dispose();
    super.dispose();
  }

  void _startEdit(StorageProfile profile) {
    setState(() {
      _editingId = profile.id;
      _name.text = profile.name;
      _endpoint.text = profile.endpoint;
      _region.text = profile.region;
      _accessKey.text = profile.accessKey;
      _secret.clear();
      _pathStyle = profile.pathStyle;
      _obscureSecret = true;
    });
  }

  void _resetForm() {
    setState(() {
      _editingId = null;
      _name.clear();
      _endpoint.clear();
      _region.text = 'us-east-1';
      _accessKey.clear();
      _secret.clear();
      _pathStyle = true;
      _obscureSecret = true;
    });
  }

  Future<void> _submit() async {
    await widget.controller.testAndSave(
      ProfileFormData(
        id: _editingId,
        name: _name.text,
        endpoint: _endpoint.text,
        region: _region.text,
        accessKey: _accessKey.text,
        secretKey: _secret.text,
        pathStyle: _pathStyle,
      ),
    );
    if (!mounted) return;
    setState(() {});
  }

  Future<String?> _promptSecret(StorageProfile profile) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _SecretPromptDialog(profileName: profile.name),
    );
    return (result == null || result.trim().isEmpty) ? null : result;
  }

  Future<void> _openProfile(StorageProfile profile) async {
    final saved = await widget.controller.readStoredSecret(profile);
    if (!mounted) return;
    var secret = saved;
    if (secret == null || secret.isEmpty) {
      secret = await _promptSecret(profile);
      if (!mounted || secret == null) return;
    }
    await widget.controller.openProfile(profile, secret);
    if (mounted) setState(() {});
  }

  Future<void> _confirmDelete(StorageProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Delete profile?'),
          content: Text(
            'This removes "${profile.name}", its secret key and its local index. Files on the server are not touched.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('confirm-delete'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed ?? false) {
      await widget.controller.deleteProfile(profile);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final controller = widget.controller;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                Row(
                  children: [
                    Icon(Icons.cloud_queue_outlined, size: 40, color: scheme.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('S3 Explorer', style: theme.textTheme.headlineSmall),
                          const Text('Read-only viewer for S3-compatible storage.'),
                        ],
                      ),
                    ),
                  ],
                ),
                if (controller.profiles.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Text('Saved profiles', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  for (final profile in controller.profiles)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: const Icon(Icons.storage_outlined),
                        title: Text(profile.name, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${profile.endpoint} · ${profile.region}${profile.pathStyle ? ' · path-style' : ''}',
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              key: ValueKey('profile-open-${profile.id}'),
                              onPressed: controller.connecting
                                  ? null
                                  : () => _openProfile(profile),
                              child: const Text('Open'),
                            ),
                            IconButton(
                              key: ValueKey('profile-edit-${profile.id}'),
                              tooltip: 'Edit',
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () => _startEdit(profile),
                            ),
                            IconButton(
                              key: ValueKey('profile-delete-${profile.id}'),
                              tooltip: 'Delete',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () => _confirmDelete(profile),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
                const SizedBox(height: 24),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          _editingId == null ? 'New connection' : 'Edit connection',
                          style: theme.textTheme.titleLarge,
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          key: const ValueKey('profile-name'),
                          controller: _name,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: 'Profile name',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const ValueKey('endpoint'),
                          controller: _endpoint,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: 'Endpoint URL',
                            hintText: 'http://localhost:9000',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const ValueKey('region'),
                          controller: _region,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: 'Region',
                            hintText: 'us-east-1',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const ValueKey('access-key'),
                          controller: _accessKey,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: 'Access key',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const ValueKey('secret-key'),
                          controller: _secret,
                          obscureText: _obscureSecret,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            labelText: 'Secret key',
                            helperText: _editingId == null
                                ? null
                                : 'Leave blank to keep the saved secret.',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: _obscureSecret ? 'Show secret' : 'Hide secret',
                              icon: Icon(
                                _obscureSecret
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                              onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        SwitchListTile(
                          key: const ValueKey('path-style'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Path-style addressing'),
                          subtitle: const Text(
                            'On by default. Works with RustFS and most self-hosted servers.',
                          ),
                          value: _pathStyle,
                          onChanged: (value) => setState(() => _pathStyle = value),
                        ),
                        if (controller.connectError != null) ...[
                          const SizedBox(height: 8),
                          Container(
                            key: const ValueKey('connect-error'),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: scheme.errorContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.error_outline, color: scheme.onErrorContainer),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    controller.connectError!,
                                    style: TextStyle(color: scheme.onErrorContainer),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.icon(
                                key: const ValueKey('test-and-save'),
                                onPressed: controller.connecting ? null : _submit,
                                icon: controller.connecting
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.cloud_done_outlined),
                                label: Text(controller.connecting ? 'Testing…' : 'Test and save'),
                              ),
                            ),
                            if (_editingId != null) ...[
                              const SizedBox(width: 8),
                              OutlinedButton(
                                key: const ValueKey('cancel-edit'),
                                onPressed: _resetForm,
                                child: const Text('Cancel'),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'The secret key is kept in the system keyring. It is sent only to this endpoint.',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}


class _SecretPromptDialog extends StatefulWidget {
  const _SecretPromptDialog({required this.profileName});

  final String profileName;

  @override
  State<_SecretPromptDialog> createState() => _SecretPromptDialogState();
}

class _SecretPromptDialogState extends State<_SecretPromptDialog> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Enter secret key'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'No stored secret was found for "${widget.profileName}". Enter it for this session.',
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('secret-prompt-field'),
              controller: _text,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Secret key'),
              onSubmitted: (value) => Navigator.of(context).pop(value),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('secret-prompt-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('secret-prompt-confirm'),
          onPressed: () => Navigator.of(context).pop(_text.text),
          child: const Text('Open'),
        ),
      ],
    );
  }
}

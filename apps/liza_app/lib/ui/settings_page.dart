import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../services/memory_provider.dart';
import '../services/app_paths.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final mem = context.watch<MemoryProvider>();
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          SwitchListTile(
            title: const Text('Pause memory'),
            subtitle: const Text('Do not write new interactions to memory'),
            value: mem.paused,
            onChanged: (v) => context.read<MemoryProvider>().setPaused(v),
          ),
          ListTile(
            title: const Text('Export memory files'),
            subtitle: const Text('Share short/medium/long text files'),
            trailing: const Icon(Icons.ios_share),
            onTap: () async {
              await _shareMemoryFiles(context);
            },
          ),
          ListTile(
            title: const Text('Wipe all memory'),
            subtitle: const Text('Delete DB and exported files'),
            textColor: Colors.red,
            iconColor: Colors.red,
            trailing: const Icon(Icons.delete_forever),
            onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Confirm wipe'),
                  content: const Text('This will delete all memory. Continue?'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Wipe')), 
                  ],
                ),
              );
              if (ok == true) {
                if (!context.mounted) return;
                context.read<MemoryProvider>().wipeAll();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('All memory wiped')));
                }
              }
            },
          ),
        ],
      ),
    );
  }

  Future<void> _shareMemoryFiles(BuildContext context) async {
    final base = await getLizaDataDirectory();
    final files = [
      File('${base.path}${Platform.pathSeparator}short_memory.txt'),
      File('${base.path}${Platform.pathSeparator}medium_memory.txt'),
      File('${base.path}${Platform.pathSeparator}long_memory.txt'),
    ].where((f) => f.existsSync()).toList();
    if (files.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No exported files found. Run Consolidate first.')));
      }
      return;
    }
    await Share.shareXFiles(files.map((f) => XFile(f.path)).toList(), text: 'Liza memory export');
  }
}

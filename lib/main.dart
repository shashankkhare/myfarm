import 'package:flutter/material.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

import 'services/farm_store.dart';
import 'ui/screens/home_shell.dart';
import 'ui/theme/farm_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  farmLog.i('Starting MyFarm Workstation / Client');
  runApp(const MyFarmApp());
}

class MyFarmApp extends StatefulWidget {
  final FarmStore? storeOverride;
  const MyFarmApp({super.key, this.storeOverride});

  @override
  State<MyFarmApp> createState() => _MyFarmAppState();
}

class _MyFarmAppState extends State<MyFarmApp> {
  late final FarmStore _store;
  late final bool _ownsStore;

  @override
  void initState() {
    super.initState();
    _ownsStore = widget.storeOverride == null;
    _store = widget.storeOverride ?? FarmStore();
    if (!_store.initialized) {
      _store.init();
    }
  }

  @override
  void dispose() {
    if (_ownsStore) {
      _store.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        return MaterialApp(
          title: 'MyFarm',
          debugShowCheckedModeBanner: false,
          theme: FarmTheme.light(),
          home: _buildHome(),
        );
      },
    );
  }

  Widget _buildHome() {
    if (_store.initError != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Failed to open local Couchbase Lite DB:\n${_store.initError}',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }
    if (!_store.initialized) {
      return const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Opening offline farm database...'),
            ],
          ),
        ),
      );
    }
    return HomeShell(store: _store);
  }
}

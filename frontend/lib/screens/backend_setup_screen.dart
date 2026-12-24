import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:frontend/widgets/moneyman_logo.dart';

import 'package:frontend/services/backend_config.dart';
import 'package:frontend/widgets/backend_connect_panel.dart';
import 'package:frontend/core/theme.dart';

/// Shown on first launch (and whenever no backend is configured). The user
/// enters the HTTP address of the backend they want to use; once a compatible
/// backend is confirmed the app proceeds to the dashboard.
class BackendSetupScreen extends StatelessWidget {
  const BackendSetupScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Align(alignment: Alignment.centerLeft, child: MoneyManTile(size: 64)),
                  const SizedBox(height: 24),
                  Text(
                    'Connect to your backend',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.text,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Enter the address of your MoneyMan server. You can '
                    'change this later in Settings and switch between backends.',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 14, height: 1.5),
                  ),
                  const SizedBox(height: 28),
                  BackendConnectPanel(
                    initialUrl: kDebugMode ? 'http://10.0.2.2:8000' : null,
                    actionLabel: 'Connect',
                    onConnected: (_) {
                      // From now on a rebuilt Navigator must start at /home, not back here (see BackendConfig.chosen).
                      BackendConfig.chosen.value = true;
                      Navigator.pushReplacementNamed(context, '/home');
                    },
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

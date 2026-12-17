import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../app_version.dart';
import '../core/theme/app_theme.dart';
import '../features/auth/auth_pages.dart';
import '../features/shell/app_shell.dart';
import 'app_controller.dart';
import 'app_scope.dart';

/// میان‌برهای کلیپ‌بورد (کپی/برش/چسباندن/انتخاب همه).
/// علاوه بر Ctrl+V و Shift+Insert، معادل آن‌ها در چیدمان کیبورد فارسی
/// (ر، ز، ط، ش) هم تعریف شده تا با کیبورد فارسی هم کار کند.
const Map<ShortcutActivator, Intent> _clipboardShortcuts =
    <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.keyV, control: true):
      PasteTextIntent(SelectionChangedCause.keyboard),
  SingleActivator(LogicalKeyboardKey.insert, shift: true):
      PasteTextIntent(SelectionChangedCause.keyboard),
  SingleActivator(LogicalKeyboardKey(0x0631), control: true):
      PasteTextIntent(SelectionChangedCause.keyboard),
  SingleActivator(LogicalKeyboardKey.keyC, control: true):
      CopySelectionTextIntent.copy,
  SingleActivator(LogicalKeyboardKey(0x0632), control: true):
      CopySelectionTextIntent.copy,
  SingleActivator(LogicalKeyboardKey.keyX, control: true):
      CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
  SingleActivator(LogicalKeyboardKey(0x0637), control: true):
      CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
  SingleActivator(LogicalKeyboardKey.keyA, control: true):
      SelectAllTextIntent(SelectionChangedCause.keyboard),
  SingleActivator(LogicalKeyboardKey(0x0634), control: true):
      SelectAllTextIntent(SelectionChangedCause.keyboard),
};

class AccountingApp extends StatelessWidget {
  final AppController controller;
  const AccountingApp({super.key, required this.controller});

  @override
  Widget build(BuildContext context) => AppScope(
        controller: controller,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => MaterialApp(
            title: kAppName,
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: controller.themeMode,
            locale: const Locale('fa', 'IR'),
            supportedLocales: const [Locale('fa', 'IR')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            builder: (context, child) => Shortcuts(
              shortcuts: _clipboardShortcuts,
              child: child ?? const SizedBox.shrink(),
            ),
            home: const _Gate(),
          ),
        ),
      );
}

class _Gate extends StatelessWidget {
  const _Gate();

  @override
  Widget build(BuildContext context) {
    final c = AppScope.of(context);
    return switch (c.phase) {
      AppPhase.booting => const SplashView(),
      AppPhase.checking => const SplashView(text: 'در حال بررسی اشتراک…'),
      AppPhase.configError => ConfigErrorPage(errors: c.configErrors),
      AppPhase.needLogin => const LoginPage(),
      AppPhase.offline => OfflinePage(message: c.message),
      AppPhase.blocked => const BlockedPage(),
      AppPhase.fatal => FatalPage(message: c.message ?? 'خطای نامشخص'),
      AppPhase.ready => const AppShell(),
    };
  }
}

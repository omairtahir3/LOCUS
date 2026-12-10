import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'theme/app_theme.dart';
import 'theme/theme_controller.dart';
import 'services/api_service.dart';
import 'services/notification_service.dart';
import 'screens/auth/login_screen.dart';
import 'screens/splash/splash_screen.dart';
import 'screens/auth/register_screen.dart';
import 'screens/auth/link_caregiver_screen.dart';
import 'screens/emergency/emergency_screen.dart';
import 'screens/home/home_screen.dart';
import 'screens/medication/medication_screen.dart';
import 'screens/activity/activity_screen.dart';
import 'screens/memory/memory_screen.dart';
import 'screens/settings/settings_screen.dart';
import 'screens/caregiver/caregiver_home_screen.dart';
import 'screens/caregiver/family_members_screen.dart';
import 'screens/caregiver/medications_screen.dart';
import 'screens/caregiver/notifications_screen.dart';
import 'screens/caregiver/location_map_screen.dart';
import 'screens/caregiver/activity_feed_screen.dart';

import 'screens/caregiver/keyframe_audit_screen.dart';
import 'screens/memory/past_interactions_screen.dart';
import 'screens/settings/relationships_manage_screen.dart';
import 'screens/items/my_items_screen.dart';
import 'screens/items/item_enroll_screen.dart';
import 'screens/location/my_location_screen.dart';
import 'screens/routine/routine_screen.dart';
import 'services/selected_user_service.dart';
import 'services/fall_detection_service.dart';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'widgets/call_overlay.dart';
import 'widgets/locus_ground.dart';
import 'widgets/locus_mark.dart';
import 'widgets/person_switcher.dart';
import 'widgets/tab_bar.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await dotenv.load(fileName: ".env");
  
  if (!kIsWeb) {
    try {
      await Firebase.initializeApp();
      debugPrint('[Firebase] Initialized successfully');
    } catch (e) {
      debugPrint('[Firebase] Initialization failed (missing config?): $e');
    }
  }

  await ApiService.init();
  await NotificationService.init();

  // Setup background message handler
  if (!kIsWeb) {
    try {
      FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
    } catch (e) {
      debugPrint('[FCM] Background handler setup failed: $e');
    }
  }

  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
  ));

  // Before runApp, so the first frame is painted in the chosen theme. Doing
  // it after mount gives one frame of the wrong one, which going dark-to-light
  // is a white flash in a dark room.
  await ThemeController.instance.load();
  runApp(const LocusApp());
}

class LocusApp extends StatelessWidget {
  const LocusApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Rebuilds the MaterialApp when the choice changes in Settings.
    return AnimatedBuilder(
      animation: ThemeController.instance,
      builder: (context, _) => MaterialApp(
      title: 'LOCUS',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeController.instance.mode,
      builder: (context, child) {
        // The flat AppColors.* names are read directly by 33 screens, so the
        // active palette has to be set before any of them build. This runs
        // inside MaterialApp, where the brightness is finally resolved --
        // themeMode.system is not known until here -- and the child builds
        // after it.
        final brightness = Theme.of(context).brightness;
        AppColors.apply(brightness);
        // Text scales with the system font setting; icons, switches, buttons
        // and padding beside it do not. Unbounded, that is what pushes a Row
        // past the edge of a 360dp screen -- and it does so on every screen at
        // once, for both roles, which is why it looked like the whole app was
        // broken rather than one layout.
        //
        // Clamped, not ignored. People who need this app often need larger
        // text, so the setting still works up to 1.3x; beyond that a label and
        // its control can no longer share a line, and honouring the request
        // would cost them the control.
        final mq = MediaQuery.of(context);
        return KeyedSubtree(
          // Without this, a theme change leaves half the app on the old
          // palette. AppColors.* is a global: changing it does not make
          // Flutter rebuild the widgets that read it, so only the parts
          // that happened to be invalidated for other reasons repaint.
          // On device that showed as a light page with dark cards and
          // dark-on-dark titles -- the family card was unreadable.
          //
          // Keying on brightness discards the subtree and builds it again
          // from scratch, so every widget reads the palette that is now
          // active. It costs one full rebuild per theme change, which
          // happens when a person flips a switch.
          key: ValueKey(brightness),
          child: MediaQuery(
          data: mq.copyWith(
            textScaler: mq.textScaler.clamp(maxScaleFactor: 1.3),
          ),
          // The page itself, under everything. Every Scaffold is transparent
          // (see AppTheme._build) so this one gradient and dot grid is the
          // ground for the whole app, the way --page is on the web, rather
          // than a flat fill repeated per screen.
          child: LocusGround(
            // A call can arrive on any screen, which is the whole point of it
            // in an emergency, so the overlay sits above the navigator.
            child: CallOverlay(child: child ?? const SizedBox.shrink()),
          ),
        ),
        );
      },
      initialRoute: '/splash',
      routes: {
        '/splash': (_) => const SplashScreen(),
        '/login': (_) => const LoginScreen(),
        '/register': (_) => const RegisterScreen(),
        '/link-caregiver': (_) => const LinkCaregiverScreen(),
        '/home': (_) => const MainShell(),
        '/relationships-manage': (_) => const RelationshipsManageScreen(),
        '/my-items': (_) => const MyItemsScreen(),
        '/item-enroll': (_) => const ItemEnrollScreen(),
        '/my-location': (_) => const MyLocationScreen(),
      },
      onGenerateRoute: (settings) {
        if (settings.name == '/past-interactions') {
          final relationshipId = settings.arguments as String;
          return MaterialPageRoute(
            builder: (context) => PastInteractionsScreen(relationshipId: relationshipId),
          );
        }
        return null;
      },
      ),
    );
  }
}

// FCM Background handler must be top-level
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  if (!kIsWeb) {
    await Firebase.initializeApp();
    debugPrint("Handling a background message: ${message.messageId}");
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _currentIndex = 0;
  final _medScreenKey = GlobalKey<MedicationScreenState>();
  final _homeScreenKey = GlobalKey<HomeScreenState>();
  final _pageCtrl = PageController();

  @override
  void initState() {
    super.initState();
    _setupFirebaseMessaging();
    if (ApiService.userRole == 'caregiver') {
      SelectedUserService().initialize();
    } else if (ApiService.userRole == 'elderly' && !kIsWeb) {
      FallDetectionService().startListening();
    }
  }

  @override
  void dispose() {
    if (ApiService.userRole == 'elderly' && !kIsWeb) {
      FallDetectionService().stopListening();
    }
    _pageCtrl.dispose();
    super.dispose();
  }

  Future<void> _setupFirebaseMessaging() async {
    if (kIsWeb) return; // Do not attempt FCM on web

    try {
      final messaging = FirebaseMessaging.instance;
      
      // Request permission
      await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      // Get FCM token
      final token = await messaging.getToken();
      if (token != null) {
        debugPrint('[FCM] Token obtained: $token');
        await _sendTokenToBackend(token);
      }

      // Listen for token refreshes
      messaging.onTokenRefresh.listen((newToken) {
        _sendTokenToBackend(newToken);
      });

      // Handle messages when app is in foreground
      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        if (message.notification != null) {
          NotificationService.showImmediate(
            title: message.notification!.title ?? 'New Alert',
            body: message.notification!.body ?? '',
          );
        }
      });
    } catch (e) {
      debugPrint('[FCM] Setup failed: $e');
    }
  }

  Future<void> _sendTokenToBackend(String token) async {
    try {
      await ApiService.put('/auth/fcm-token', {'token': token});
      debugPrint('[FCM] Token sent to backend successfully');
    } catch (e) {
      debugPrint('[FCM] Failed to send token to backend: $e');
    }
  }

  bool get _isCaregiver => ApiService.userRole == 'caregiver';

  /// An elderly account differs from a normal one by exactly one destination.
  ///
  /// "Where I am" needs somebody to be looking after you -- it offers walking
  /// directions home and it is the screen an elderly wearer opens when they
  /// are lost. A normal 'user' account tracks itself and has no caregiver, so
  /// the screen would be empty for them.
  bool get _isElderly => ApiService.userRole == 'elderly';

  List<Widget> get _screens => _isCaregiver
      ? [
          const FamilyMembersScreen(),
          const CaregiverHomeScreen(),
          const RoutineScreen(embedded: true),
          const ActivityFeedScreen(),
          const LocationMapScreen(embedded: true),
          const CaregiverMedicationsScreen(),
          const KeyframeAuditScreen(embedded: true),
          const SettingsScreen(),
        ]
      : [
          // isVisible for the same reason MemoryScreen takes one: every tab
          // stays mounted (see the PageView in build), and the SOS voice
          // listener would otherwise hold the microphone while the person is
          // on another tab trying to use it.
          // isVisible gates the microphone, not just the screen. The
          // "I'm lost" listener lives in HomeScreen and refuses to open the
          // mic unless this is true -- so with the switch now also on the
          // Emergency tab, arming it from there has to count as visible, or
          // the toggle would flip and nothing would listen.
          HomeScreen(
            key: _homeScreenKey,
            isVisible: _currentIndex == 0 || (_isElderly && _currentIndex == 1),
          ),
          // Emergency sits second, directly after Today, for the people who
          // need it. A wearer reaching for help should not be scrolling a
          // dashboard or hunting along a bar.
          if (_isElderly) const EmergencyScreen(),
          const RoutineScreen(embedded: true),
          const ActivityScreen(),
          MemoryScreen(isVisible: _currentIndex == (_isElderly ? 4 : 3)),
          MedicationScreen(key: _medScreenKey),
          const KeyframeAuditScreen(embedded: true),
          if (_isElderly) const MyLocationScreen(embedded: true),
          const SettingsScreen(),
        ];

  /// The destinations navItems.js marks `primary: true`, with the web's own
  /// labels. "Home" and "Meds" were this app's words; the product calls them
  /// Today and Medication.
  ///
  /// The wearer's four are now the web's four exactly. Belongings and People
  /// were here and are not dock items on the web, for the reason navItems.js
  /// gives: both are management screens you go to having decided to enrol a
  /// thing or name a face, not places you open the app to be, and both
  /// already have a door in Settings. Activity and Memory took the slots --
  /// the day's events and the search over them, which are what somebody
  /// opens this app wanting.
  ///
  /// The glyphs are the web dock's too, which is a different set from the one
  /// this file had. navItems.js draws Family with lucide's `Users` -- two
  /// people -- where this used Icons.family_restroom, the adult-and-child
  /// pictogram off a lavatory door, and it was the one icon in either bar
  /// that did not look like it came from the same family as the rest. The
  /// bells go to the thin outline for the same reason the top bar's did.
  List<LocusTab> get _navItems => _isCaregiver
      ? [
          const LocusTab(icon: Icons.people_outline, activeIcon: Icons.people, label: 'Family'),
          const LocusTab(icon: Icons.home_outlined, activeIcon: Icons.home, label: 'Today'),
          const LocusTab(icon: Icons.calendar_month_outlined, activeIcon: Icons.calendar_month, label: 'Routine'),
          // "Activity Feed" for a caregiver: this tab is ActivityFeedScreen,
          // a different screen from the wearer's own Activity.
          const LocusTab(icon: Icons.timeline_outlined, activeIcon: Icons.timeline, label: 'Activity Feed'),
          const LocusTab(icon: Icons.place_outlined, activeIcon: Icons.place, label: 'Location'),
          const LocusTab(icon: Icons.medication_outlined, activeIcon: Icons.medication, label: 'Medication'),
          const LocusTab(icon: Icons.photo_library_outlined, activeIcon: Icons.photo_library, label: 'Live feed'),
          _profileTab,
        ]
      : [
          const LocusTab(icon: Icons.home_outlined, activeIcon: Icons.home, label: 'Today'),
          if (_isElderly)
            const LocusTab(
                icon: Icons.emergency_outlined,
                activeIcon: Icons.emergency_rounded,
                label: 'Emergency'),
          const LocusTab(icon: Icons.calendar_month_outlined, activeIcon: Icons.calendar_month, label: 'Routine'),
          const LocusTab(icon: Icons.timeline_outlined, activeIcon: Icons.timeline, label: 'Activity'),
          const LocusTab(icon: Icons.search_outlined, activeIcon: Icons.search, label: 'Memory'),
          const LocusTab(icon: Icons.medication_outlined, activeIcon: Icons.medication, label: 'Medication'),
          const LocusTab(icon: Icons.photo_library_outlined, activeIcon: Icons.photo_library, label: 'Live feed'),
          if (_isElderly)
            const LocusTab(icon: Icons.place_outlined, activeIcon: Icons.place, label: 'Where I am'),
          _profileTab,
        ];

  /// Last in every bar, and the only one that is a face rather than a glyph.
  ///
  /// It opens Settings. That is why there is no gear in the top bar any more:
  /// an account-level destination belongs with the account, and the top bar
  /// had a control nobody needed on screen at all times.
  static const _profileTab = LocusTab(
    icon: Icons.person_outline,
    activeIcon: Icons.person,
    label: 'Profile',
    avatar: true,
  );

  @override
  Widget build(BuildContext context) {
    // Clamp index if switching between roles
    if (_currentIndex >= _screens.length) _currentIndex = 0;

    return Scaffold(
      appBar: AppBar(
        // Centred, so the mark reads as the app's name rather than as the
        // first item in a row of controls. Nothing sits on the left, so
        // left-aligning it only made the bar look unfinished.
        centerTitle: true,
        title: const LocusMark(height: 24),
        actions: [
          _DockIconButton(
            // The thin bell, which is the shape lucide's Bell draws on the
            // web. notifications_outlined is Material's heavier one and it
            // was the odd weight out beside the tab bar's glyphs.
            icon: Icons.notifications_none_rounded,
            tooltip: 'Alerts',
            onPressed: () => _push(const NotificationsScreen(), 'Notifications'),
          ),
          // No gear and no overflow menu. Settings is the profile tab at the
          // end of the bar now, where an account-level destination belongs,
          // and the bell is the only thing up here that has to be reachable
          // from every screen at every moment.
        ],
        // Whose day this is, for a caregiver. One control at the top instead
        // of the five that were scattered through the screens below.
        bottom: _isCaregiver ? const PersonSwitcherBar() : null,
      ),
      // Swipe between destinations, following the finger.
      //
      // This was a flick detector over an IndexedStack, which jumped a whole
      // screen the moment you let go -- no sense of the next page arriving,
      // and no way to change your mind halfway. A PageView drags the page
      // with the thumb and settles where it is released.
      //
      // _KeepAlive is what makes that safe. A PageView disposes the pages you
      // are not next to, and several here must stay mounted: HomeScreen holds
      // the SOS voice listener, MemoryScreen holds a timer, and both reload
      // keys below address State that has to still exist. Keeping them alive
      // gives the IndexedStack's lifetime with the PageView's gesture.
      body: PageView(
        controller: _pageCtrl,
        onPageChanged: _onPageChanged,
        children: [
          for (final screen in _screens) _KeepAlive(child: screen),
        ],
      ),
      // The web's .tabbar: a floating bar inset from three edges with the
      // active destination as a tinted chip, not an edge-to-edge slab with a
      // hairline on top. LocusTabBar was written to match it and then never
      // wired up -- this is the same destinations through that widget.
      bottomNavigationBar: LocusTabBar(
        items: _navItems,
        currentIndex: _currentIndex,
        onTap: _goTo,
      ),
    );
  }

  /// Open a screen that has no tab of its own, under this shell's chrome.
  void _push(Widget screen, String title) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: Text(title,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
          ),
          body: screen,
        ),
      ),
    );
  }

  /// Tapping a tab: animate there, so the move reads the same as a swipe.
  void _goTo(int i) {
    if (i == _currentIndex) return;
    _pageCtrl.animateToPage(
      i,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  /// Where the PageView actually landed -- by tap or by thumb.
  void _onPageChanged(int i) {
    setState(() => _currentIndex = i);
    // Force active screens to reload when switching to them. Today is 0 for
    // every wearer; Medication is 4, or 5 once the elderly Emergency tab is
    // inserted after Today.
    if (!_isCaregiver) {
      if (i == 0) _homeScreenKey.currentState?.reload();
      if (i == (_isElderly ? 5 : 4)) _medScreenKey.currentState?.reload();
    }
  }
}

// The caregiver's More screen used to be here. Its seven tiles -- Location,
// Routine, Medication, Activity, Memory, Keyframes, Settings -- are now six
// tabs in the bar and two entries in _OverflowMenu, so nothing it reached has
// been lost and nothing needs a second door.

// The wearer's More screen used to be here. Everything it reached --
// Where I am, Routine, Activity, Memory, Keyframes, Settings -- is a tab in
// the bar now, and Settings is the profile tab at the end of it, so there is
// nothing left for a More screen to hold.


/// The web's `.dock-icon-btn`: a 40px disc with a hairline, not a bare glyph.
///
///     .dock-icon-btn { width: 40px; height: 40px; border-radius: 50%;
///                      border: 1px solid var(--border);
///                      background: var(--surface); color: var(--text-secondary) }
///
/// One difference, and it is forced: the web's dock floats over the page, so
/// a --surface disc on it has something to contrast with. This app bar is
/// itself --surface, so the disc takes --surface-2 and the ring does the
/// separating. Same idea, one step down instead of one step up.
class _DockIconButton extends StatelessWidget {
  const _DockIconButton({
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Tooltip(
        message: tooltip ?? '',
        child: Material(
          color: AppColors.surface2,
          shape: CircleBorder(side: BorderSide(color: AppColors.border)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            child: SizedBox(
              // 42, not the web's 40: the touch floor for this audience is
              // 44 and the AppBar's own padding is what makes up the rest.
              width: 42,
              height: 42,
              child: Icon(icon, size: 22, color: AppColors.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}


/// Keeps a PageView page mounted when it is not the page you are on.
///
/// A PageView builds the pages next to you and disposes the rest. Several of
/// these must stay alive regardless: HomeScreen owns the SOS voice listener,
/// MemoryScreen owns a timer, and the GlobalKeys in the shell address State
/// that has to still be there when a reload is asked for.
///
/// ponytail: the three lines Flutter provides for this. No package, no
/// bespoke cache -- AutomaticKeepAliveClientMixin is the mechanism PageView
/// itself checks for.
class _KeepAlive extends StatefulWidget {
  const _KeepAlive({required this.child});

  final Widget child;

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

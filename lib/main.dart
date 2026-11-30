import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeBackgroundService();
  runApp(const DefenseRunApp());
}

// ---------------------------------------------------------------------------
// BACKGROUND SERVICE INITIALIZATION
// ---------------------------------------------------------------------------
Future<void> initializeBackgroundService() async {
  final service = FlutterBackgroundService();

  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onServiceStart,
      autoStart: false,
      isForegroundMode: true,
      notificationChannelId: 'defense_run_tracker',
      initialNotificationTitle: 'Physical Training Active',
      initialNotificationContent: 'GPS Lap Engine ready',
      foregroundServiceNotificationId: 888,
    ),
    iosConfiguration: IosConfiguration(
      autoStart: false,
      onForeground: onServiceStart,
      onBackground: onIosBackground,
    ),
  );
}

@pragma('vm:entry-point')
Future<bool> onIosBackground(ServiceInstance service) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  return true;
}

// ---------------------------------------------------------------------------
// BACKGROUND ENGINE: ISOLATE ENTRY POINT
// ---------------------------------------------------------------------------
@pragma('vm:entry-point')
void onServiceStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  final FlutterTts flutterTts = FlutterTts();
  await flutterTts.setLanguage("hi-IN");
  await flutterTts.setSpeechRate(0.5);
  await flutterTts.setPitch(1.0);

  double? startLat;
  double? startLng;
  double? lastLat;
  double? lastLng;
  double totalDistance = 0.0;
  int currentLap = 0;
  int elapsedSeconds = 0;
  int totalLaps = 4;
  DateTime lapStartTime = DateTime.now();

  StreamSubscription<Position>? positionStream;
  Timer? secondTimer;

  // Haversine calculation
  double calculateDist(double lat1, double lon1, double lat2, double lon2) {
    const p = 0.017453292519943295;
    final a = 0.5 -
        cos((lat2 - lat1) * p) / 2 +
        cos(lat1 * p) * cos(lat2 * p) * (1 - cos((lon2 - lon1) * p)) / 2;
    return 12742 * asin(sqrt(a)) * 1000; // in meters
  }

  // Ticker timer for seconds & notification update
  secondTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
    elapsedSeconds++;

    if (service is AndroidServiceInstance) {
      service.setForegroundNotificationInfo(
        title: "Defense Run Active: Lap $currentLap / $totalLaps",
        content: "Time: ${elapsedSeconds ~/ 60}:${(elapsedSeconds % 60).toString().padLeft(2, '0')} | Dist: ${totalDistance.toInt()}m",
      );
    }

    service.invoke('update_metrics', {
      'elapsedSeconds': elapsedSeconds,
      'totalDistance': totalDistance,
      'currentLap': currentLap,
    });
  });

  // Location Stream with High Precision
  const LocationSettings locationSettings = LocationSettings(
    accuracy: LocationAccuracy.high,
    distanceFilter: 3, // Update every 3 meters
  );

  positionStream = Geolocator.getPositionStream(locationSettings: locationSettings)
      .listen((Position position) async {
    // Pehla GPS coordinate fix
    if (startLat == null || startLng == null) {
      startLat = position.latitude;
      startLng = position.longitude;
      lastLat = position.latitude;
      lastLng = position.longitude;
      await flutterTts.speak("Rally start. Ground track GPS lock ho gaya hai.");
      return;
    }

    // Incremental distance add karein
    double stepDist = calculateDist(lastLat!, lastLng!, position.latitude, position.longitude);
    totalDistance += stepDist;
    lastLat = position.latitude;
    lastLng = position.longitude;

    // 400m Track Anti-Ghost Lap Logic (380m sieve + 18m virtual gate)
    double distToStartGate = calculateDist(position.latitude, position.longitude, startLat!, startLng!);
    double minLapDistanceThreshold = (currentLap + 1) * 380.0;

    if (totalDistance >= minLapDistanceThreshold && distToStartGate <= 18.0) {
      currentLap++;
      int lapSeconds = DateTime.now().difference(lapStartTime).inSeconds;
      lapStartTime = DateTime.now();

      String speechCue = "Lap $currentLap complete. Time: $lapSeconds second.";
      if (currentLap == totalLaps) {
        speechCue += " Race complete! Excellent effort.";
      } else if (currentLap == totalLaps - 1) {
        speechCue += " Aakhri round bacha hai, full effort lagayein!";
      }

      await flutterTts.speak(speechCue);
    }
  });

  // Stop Command Listener
  service.on('stop_service').listen((event) async {
    secondTimer?.cancel();
    await positionStream?.cancel();
    await flutterTts.stop();
    await service.stopSelf();
  });
}

// ---------------------------------------------------------------------------
// FRONTEND UI APPLICATION
// ---------------------------------------------------------------------------
class DefenseRunApp extends StatelessWidget {
  const DefenseRunApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
      ),
      home: const TrackerDashboard(),
    );
  }
}

class TrackerDashboard extends StatefulWidget {
  const TrackerDashboard({super.key});

  @override
  State<TrackerDashboard> createState() => _TrackerDashboardState();
}

class _TrackerDashboardState extends State<TrackerDashboard> {
  bool isTracking = false;
  int elapsedSeconds = 0;
  double distanceMeters = 0.0;
  int lapCount = 0;

  @override
  void initState() {
    super.initState();
    _listenToBackgroundService();
  }

  void _listenToBackgroundService() {
    FlutterBackgroundService().on('update_metrics').listen((event) {
      if (mounted && event != null) {
        setState(() {
          elapsedSeconds = event['elapsedSeconds'] ?? 0;
          distanceMeters = (event['totalDistance'] as num?)?.toDouble() ?? 0.0;
          lapCount = event['currentLap'] ?? 0;
        });
      }
    });
  }

  Future<bool> _requestPermissions() async {
    Map<Permission, PermissionStatus> statuses = await [
      Permission.location,
      Permission.notification,
    ].request();

    if (statuses[Permission.location]!.isGranted) {
      // Background location permission Android 10+
      if (Platform.isAndroid) {
        var bgStatus = await Permission.locationAlways.request();
        return bgStatus.isGranted;
      }
      return true;
    }
    return false;
  }

  void _toggleTracking() async {
    final service = FlutterBackgroundService();
    bool running = await service.isRunning();

    if (running) {
      service.invoke('stop_service');
      setState(() {
        isTracking = false;
      });
    } else {
      bool permissionGranted = await _requestPermissions();
      if (!permissionGranted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text("Location & Background Permission zaruri hai.")),
          );
        }
        return;
      }

      setState(() {
        elapsedSeconds = 0;
        distanceMeters = 0.0;
        lapCount = 0;
        isTracking = true;
      });
      await service.startService();
    }
  }

  String _formatTime(int sec) {
    int m = sec ~/ 60;
    int s = sec % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("DEFENSE RUN COACH", style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1.2)),
        centerTitle: true,
        backgroundColor: const Color(0xFF1E293B),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 20.0),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
                decoration: BoxDecoration(
                  color: isTracking ? Colors.green.withOpacity(0.2) : Colors.red.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  isTracking ? "RUNNING ACTIVE (SCREEN-OFF SECURE)" : "STANDBY - READY",
                  style: TextStyle(
                    color: isTracking ? Colors.greenAccent : Colors.redAccent,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 35),
              Text(
                _formatTime(elapsedSeconds),
                style: const TextStyle(
                  fontSize: 74,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                  color: Colors.white,
                  letterSpacing: -2,
                ),
              ),
              const Text("ELAPSED TIME", style: TextStyle(color: Colors.white38, letterSpacing: 2, fontSize: 12)),
              const SizedBox(height: 40),
              Row(
                children: [
                  Expanded(
                    child: _buildMetricTile("LAPS", "$lapCount / 4", Colors.orangeAccent),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _buildMetricTile("DISTANCE", "${distanceMeters.toInt()} m", Colors.cyanAccent),
                  ),
                ],
              ),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: ElevatedButton(
                  onPressed: _toggleTracking,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isTracking ? const Color(0xFFEF4444) : const Color(0xFF10B981),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                  child: Text(
                    isTracking ? "FINISH / STOP RUN" : "START PHYSICAL TEST",
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white, letterSpacing: 1.2),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMetricTile(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: Colors.white38, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.5)),
          const SizedBox(height: 8),
          Text(value, style: TextStyle(color: color, fontSize: 26, fontWeight: FontWeight.bold, fontFamily: 'monospace')),
        ],
      ),
    );
  }
}

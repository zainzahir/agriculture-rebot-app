// ============================================================================
// 4WD Robot Car — Bluetooth Classic (HC-05) Controller
// Flutter Mobile Application  •  Android / iOS
//
// Protocol:  F=Forward  B=Backward  L=Left  R=Right  +=SpeedUp  -=SpeedDown
// Baud rate on HC-05 hardware: 38 400
// ============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bluetooth_serial_ble/flutter_bluetooth_serial_ble.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ─── Entry Point ─────────────────────────────────────────────────────────────

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  runApp(const RobotCarApp());
}

// ─── Root Application ────────────────────────────────────────────────────────

class RobotCarApp extends StatelessWidget {
  const RobotCarApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '4WD Robot Car Controller',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0A0E1A),
        fontFamily: 'Roboto',
        colorSchemeSeed: const Color(0xFF00D4FF),
        useMaterial3: true,
      ),
      home: const ControllerScreen(),
    );
  }
}

// ─── Main Controller Screen ─────────────────────────────────────────────────

class ControllerScreen extends StatefulWidget {
  const ControllerScreen({super.key});

  @override
  State<ControllerScreen> createState() => _ControllerScreenState();
}

class _ControllerScreenState extends State<ControllerScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // Bluetooth state
  FlutterBluetoothSerial bluetooth = FlutterBluetoothSerial.instance;
  BluetoothConnection? _connection;
  List<BluetoothDevice> _pairedDevices = [];
  BluetoothDevice? _selectedDevice;
  bool _isConnecting = false;
  bool _isConnected = false;
  bool _isDiscovering = false;

  // Last connected device info
  String? _lastDeviceAddress;
  String? _lastDeviceName;

  // Speed state (visual only – the Arduino handles actual PWM)
  int _speedLevel = 5; // 1..10
  static const int _minSpeed = 1;
  static const int _maxSpeed = 10;

  // Periodic transmission timer for touch-and-hold
  Timer? _sendTimer;
  String? _activeCommand; // currently held direction

  // Animation controllers
  late AnimationController _pulseController;
  late AnimationController _connectionGlowController;

  // Bluetooth state change listener
  StreamSubscription<BluetoothState>? _stateSubscription;

  // ── Lifecycle ──────────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);
    _connectionGlowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _loadLastConnectedDevice();
    _initBluetooth();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stateSubscription?.cancel();
    _sendTimer?.cancel();
    _pulseController.dispose();
    _connectionGlowController.dispose();
    _disconnect();
    super.dispose();
  }

  Future<void> _loadLastConnectedDevice() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      setState(() {
        _lastDeviceAddress = prefs.getString('last_device_address');
        _lastDeviceName = prefs.getString('last_device_name');
      });
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadPairedDevices();
    }
  }

  Future<void> _initBluetooth() async {
    // Check if enabled, request if not
    try {
      bool? isEnabled = await bluetooth.isEnabled;
      if (isEnabled == false) {
        await bluetooth.requestEnable();
      }
    } catch (_) {}

    // Load paired devices initially
    await _loadPairedDevices();

    // Listen for state changes
    _stateSubscription = bluetooth.onStateChanged().listen((state) {
      if (state == BluetoothState.STATE_ON) {
        _loadPairedDevices();
      } else if (state == BluetoothState.STATE_OFF) {
        setState(() {
          _pairedDevices.clear();
          _isConnected = false;
        });
      }
    });
  }

  // ── Bluetooth helpers ──────────────────────────────────────────────────────

  Future<void> _loadPairedDevices() async {
    try {
      bool? isEnabled = await bluetooth.isEnabled;
      if (isEnabled == true) {
        final devices = await bluetooth.getBondedDevices();
        setState(() => _pairedDevices = devices);
      } else {
        setState(() => _pairedDevices = []);
      }
    } catch (e) {
      _showSnackBar('Failed to load paired devices: $e');
    }
  }

  Future<void> _discoverDevices() async {
    if (_isDiscovering) return;

    // Check if enabled first
    try {
      bool? isEnabled = await bluetooth.isEnabled;
      if (isEnabled == false) {
        bool? turnedOn = await bluetooth.requestEnable();
        if (turnedOn != true) return; // User refused to turn on Bluetooth
      }
    } catch (_) {}

    setState(() {
      _isDiscovering = true;
      _pairedDevices.clear();
    });

    try {
      // First load bonded (paired) devices
      final bonded = await bluetooth.getBondedDevices();
      setState(() => _pairedDevices = bonded);

      // Also start discovery for new devices
      bluetooth.startDiscovery().listen(
        (result) {
          final exists = _pairedDevices.any(
            (d) => d.address == result.device.address,
          );
          if (!exists) {
            setState(() => _pairedDevices.add(result.device));
          }
        },
        onDone: () => setState(() => _isDiscovering = false),
        onError: (_) => setState(() => _isDiscovering = false),
      );
    } catch (e) {
      setState(() => _isDiscovering = false);
      _showSnackBar('Discovery error: $e');
    }
  }

  Future<void> _connect(BluetoothDevice device) async {
    if (_isConnecting) return;
    setState(() => _isConnecting = true);

    try {
      final connection = await BluetoothConnection.toAddress(device.address);
      setState(() {
        _connection = connection;
        _isConnected = true;
        _isConnecting = false;
      });
      _connectionGlowController.forward();
      _showSnackBar('Connected to ${device.name ?? device.address}');

      // Save last connected device info
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('last_device_address', device.address);
        await prefs.setString('last_device_name', device.name ?? 'HC-05');
        setState(() {
          _lastDeviceAddress = device.address;
          _lastDeviceName = device.name ?? 'HC-05';
        });
      } catch (_) {}

      // Listen for disconnection
      connection.input?.listen(
        (_) {}, // We don't expect incoming data, but keep the listener alive
        onDone: () => _onDisconnected(),
        onError: (_) => _onDisconnected(),
        cancelOnError: true,
      );
    } catch (e) {
      setState(() {
        _isConnecting = false;
        _isConnected = false;
      });
      _showSnackBar('Connection failed: $e');
    }
  }

  void _onDisconnected() {
    _sendTimer?.cancel();
    _activeCommand = null;
    if (mounted) {
      setState(() {
        _isConnected = false;
        _connection = null;
      });
      _connectionGlowController.reverse();
      _showSnackBar('Bluetooth disconnected');
    }
  }

  Future<void> _disconnect() async {
    _sendTimer?.cancel();
    _activeCommand = null;
    try {
      await _connection?.close();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _isConnected = false;
        _connection = null;
      });
      _connectionGlowController.reverse();
    }
  }

  // ── Command transmission ───────────────────────────────────────────────────

  void _sendCommand(String cmd) {
    if (!_isConnected || _connection == null) return;
    try {
      _connection!.output.add(Uint8List.fromList(utf8.encode(cmd)));
      _connection!.output.allSent.catchError((_) => _onDisconnected());
    } catch (e) {
      _onDisconnected();
    }
  }

  /// Called when a directional button is pressed (finger down).
  void _onDirectionStart(String cmd) {
    if (!_isConnected) return;
    _activeCommand = cmd;
    _sendCommand(cmd); // send immediately on first touch
    _sendTimer?.cancel();
    _sendTimer = Timer.periodic(const Duration(milliseconds: 80), (_) {
      if (_activeCommand == cmd) {
        _sendCommand(cmd);
      }
    });
    setState(() {}); // refresh visual highlight
  }

  /// Called when the finger lifts off any directional button.
  void _onDirectionStop() {
    _sendTimer?.cancel();
    _sendTimer = null;
    _activeCommand = null;
    _sendCommand('S'); // Send STOP command to Arduino
    setState(() {}); // refresh visual highlight
  }

  void _speedUp() {
    if (_speedLevel < _maxSpeed) {
      setState(() => _speedLevel++);
      _sendCommand('+');
      HapticFeedback.lightImpact();
    }
  }

  void _speedDown() {
    if (_speedLevel > _minSpeed) {
      setState(() => _speedLevel--);
      _sendCommand('-');
      HapticFeedback.lightImpact();
    }
  }

  // ── Utility ────────────────────────────────────────────────────────────────

  void _showSnackBar(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          backgroundColor: const Color(0xFF1A2035),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _buildStatusBar(),
            _buildQuickConnectCard(),
            _buildDeviceSelector(),
            const Spacer(flex: 1),
            _buildSpeedControl(),
            const SizedBox(height: 12),
            _buildDpad(),
            const Spacer(flex: 2),
            _buildFooter(),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // ── Status Bar ─────────────────────────────────────────────────────────────

  Widget _buildStatusBar() {
    return AnimatedBuilder(
      animation: _connectionGlowController,
      builder: (context, child) {
        final glowOpacity = _connectionGlowController.value * 0.4;
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: _isConnected
                  ? [
                      const Color(
                        0xFF00E676,
                      ).withValues(alpha: 0.15 + glowOpacity),
                      const Color(
                        0xFF00C853,
                      ).withValues(alpha: 0.08 + glowOpacity),
                    ]
                  : [
                      const Color(0xFFFF1744).withValues(alpha: 0.12),
                      const Color(0xFFD50000).withValues(alpha: 0.06),
                    ],
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _isConnected
                  ? const Color(0xFF00E676).withValues(alpha: 0.4)
                  : const Color(0xFFFF1744).withValues(alpha: 0.3),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color:
                    (_isConnected
                            ? const Color(0xFF00E676)
                            : const Color(0xFFFF1744))
                        .withValues(alpha: 0.15),
                blurRadius: 20,
                spreadRadius: -2,
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _isConnected
                      ? const Color(0xFF00E676)
                      : const Color(0xFFFF1744),
                  boxShadow: [
                    BoxShadow(
                      color:
                          (_isConnected
                                  ? const Color(0xFF00E676)
                                  : const Color(0xFFFF1744))
                              .withValues(alpha: 0.6),
                      blurRadius: 8,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                _isConnecting
                    ? 'CONNECTING…'
                    : _isConnected
                    ? 'CONNECTED'
                    : 'DISCONNECTED',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.8,
                  color: _isConnected
                      ? const Color(0xFF00E676)
                      : const Color(0xFFFF1744),
                ),
              ),
              const Spacer(),
              if (_isConnected)
                IconButton(
                  icon: const Icon(Icons.link_off_rounded, size: 20),
                  color: Colors.white54,
                  onPressed: _disconnect,
                  tooltip: 'Disconnect',
                ),
            ],
          ),
        );
      },
    );
  }

  // ── Quick Connect Card ─────────────────────────────────────────────────────

  Widget _buildQuickConnectCard() {
    if (_isConnected || _lastDeviceAddress == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFF111829),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: const Color(0xFF00D4FF).withValues(alpha: 0.15),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF00D4FF).withValues(alpha: 0.05),
              blurRadius: 16,
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF00D4FF).withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.bolt_rounded,
                color: Color(0xFF00D4FF),
                size: 24,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'QUICK CONNECT',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.5,
                      color: Color(0xFF00D4FF),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _lastDeviceName ?? 'HC-05',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    _lastDeviceAddress!,
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.white.withValues(alpha: 0.4),
                    ),
                  ),
                ],
              ),
            ),
            ElevatedButton(
              onPressed: _isConnecting
                  ? null
                  : () {
                      _connect(
                        BluetoothDevice(
                          address: _lastDeviceAddress!,
                          name: _lastDeviceName,
                        ),
                      );
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF00D4FF),
                foregroundColor: Colors.black,
                elevation: 2,
                shadowColor: const Color(0xFF00D4FF).withValues(alpha: 0.4),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              ),
              child: _isConnecting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(Colors.black),
                      ),
                    )
                  : const Text(
                      'Connect',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Device Selector ────────────────────────────────────────────────────────

  Widget _buildDeviceSelector() {
    if (_isConnected) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        children: [
          // Scan button
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _isDiscovering ? null : _discoverDevices,
              icon: _isDiscovering
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.bluetooth_searching_rounded),
              label: Text(_isDiscovering ? 'Scanning…' : 'Scan for Devices'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF00D4FF),
                side: const BorderSide(color: Color(0xFF00D4FF), width: 1.2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          const SizedBox(height: 10),
          // Device list
          if (_pairedDevices.isNotEmpty)
            Container(
              constraints: const BoxConstraints(maxHeight: 200),
              decoration: BoxDecoration(
                color: const Color(0xFF111829),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white10, width: 1),
              ),
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: _pairedDevices.length,
                separatorBuilder: (_, __) =>
                    const Divider(height: 1, indent: 16, endIndent: 16),
                itemBuilder: (context, index) {
                  final device = _pairedDevices[index];
                  final isHC05 = (device.name ?? '').toUpperCase().contains(
                    'HC-05',
                  );
                  return ListTile(
                    dense: true,
                    leading: Icon(
                      isHC05
                          ? Icons.directions_car_rounded
                          : Icons.bluetooth_rounded,
                      color: isHC05 ? const Color(0xFF00D4FF) : Colors.white38,
                    ),
                    title: Text(
                      device.name ?? 'Unknown Device',
                      style: TextStyle(
                        color: isHC05 ? Colors.white : Colors.white60,
                        fontWeight: isHC05
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                    subtitle: Text(
                      device.address,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.white30,
                      ),
                    ),
                    trailing: isHC05
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFF00D4FF,
                              ).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text(
                              'HC-05',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF00D4FF),
                                letterSpacing: 1,
                              ),
                            ),
                          )
                        : null,
                    onTap: () => _connect(device),
                  );
                },
              ),
            ),
          if (_pairedDevices.isEmpty && !_isDiscovering)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                'Tap "Scan" to find your HC-05 module',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.35),
                  fontSize: 13,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Speed Control ──────────────────────────────────────────────────────────

  Widget _buildSpeedControl() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _SpeedButton(
            icon: Icons.remove_rounded,
            onPressed: _isConnected ? _speedDown : null,
            heroTag: 'speed_down',
          ),
          const SizedBox(width: 16),
          // Speed bar
          Expanded(
            child: Column(
              children: [
                const Text(
                  'SPEED',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2.5,
                    color: Colors.white38,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(_maxSpeed, (i) {
                    final active = i < _speedLevel;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      width: 16,
                      height: 8,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(3),
                        color: active
                            ? _speedColor(_speedLevel)
                            : Colors.white.withValues(alpha: 0.08),
                        boxShadow: active
                            ? [
                                BoxShadow(
                                  color: _speedColor(
                                    _speedLevel,
                                  ).withValues(alpha: 0.5),
                                  blurRadius: 6,
                                ),
                              ]
                            : null,
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 4),
                Text(
                  '$_speedLevel / $_maxSpeed',
                  style: TextStyle(
                    fontSize: 12,
                    color: _speedColor(_speedLevel).withValues(alpha: 0.9),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          _SpeedButton(
            icon: Icons.add_rounded,
            onPressed: _isConnected ? _speedUp : null,
            heroTag: 'speed_up',
          ),
        ],
      ),
    );
  }

  Color _speedColor(int level) {
    if (level <= 3) return const Color(0xFF00E676);
    if (level <= 6) return const Color(0xFFFFEA00);
    if (level <= 8) return const Color(0xFFFF9100);
    return const Color(0xFFFF1744);
  }

  // ── D-Pad ──────────────────────────────────────────────────────────────────

  Widget _buildDpad() {
    const double btnSize = 82;
    const double spacing = 6;

    return SizedBox(
      width: btnSize * 3 + spacing * 2,
      height: btnSize * 3 + spacing * 2,
      child: Stack(
        children: [
          // Center decoration ring
          Center(
            child: AnimatedBuilder(
              animation: _pulseController,
              builder: (_, __) {
                final scale = 1.0 + _pulseController.value * 0.04;
                return Transform.scale(
                  scale: scale,
                  child: Container(
                    width: btnSize * 1.1,
                    height: btnSize * 1.1,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _isConnected
                            ? const Color(0xFF00D4FF).withValues(alpha: 0.15)
                            : Colors.white.withValues(alpha: 0.04),
                        width: 2,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          // Center dot
          Center(
            child: Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _isConnected
                    ? const Color(0xFF00D4FF).withValues(alpha: 0.25)
                    : Colors.white.withValues(alpha: 0.06),
                border: Border.all(
                  color: _isConnected
                      ? const Color(0xFF00D4FF).withValues(alpha: 0.5)
                      : Colors.white12,
                  width: 1.5,
                ),
              ),
            ),
          ),
          // UP
          Positioned(
            top: 0,
            left: btnSize + spacing,
            child: _DirectionalButton(
              icon: Icons.keyboard_arrow_up_rounded,
              command: 'F',
              isActive: _activeCommand == 'F',
              enabled: _isConnected,
              onStart: _onDirectionStart,
              onStop: _onDirectionStop,
            ),
          ),
          // DOWN
          Positioned(
            bottom: 0,
            left: btnSize + spacing,
            child: _DirectionalButton(
              icon: Icons.keyboard_arrow_down_rounded,
              command: 'B',
              isActive: _activeCommand == 'B',
              enabled: _isConnected,
              onStart: _onDirectionStart,
              onStop: _onDirectionStop,
            ),
          ),
          // LEFT
          Positioned(
            top: btnSize + spacing,
            left: 0,
            child: _DirectionalButton(
              icon: Icons.keyboard_arrow_left_rounded,
              command: 'L',
              isActive: _activeCommand == 'L',
              enabled: _isConnected,
              onStart: _onDirectionStart,
              onStop: _onDirectionStop,
            ),
          ),
          // RIGHT
          Positioned(
            top: btnSize + spacing,
            right: 0,
            child: _DirectionalButton(
              icon: Icons.keyboard_arrow_right_rounded,
              command: 'R',
              isActive: _activeCommand == 'R',
              enabled: _isConnected,
              onStart: _onDirectionStart,
              onStop: _onDirectionStop,
            ),
          ),
        ],
      ),
    );
  }

  // ── Footer ─────────────────────────────────────────────────────────────────

  Widget _buildFooter() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Text(
        'Touch & hold direction buttons to drive  •  Release to stop',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 11,
          color: Colors.white.withValues(alpha: 0.25),
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
//  Directional Button Widget (GestureDetector with touch-and-hold logic)
// ═══════════════════════════════════════════════════════════════════════════════

class _DirectionalButton extends StatelessWidget {
  final IconData icon;
  final String command;
  final bool isActive;
  final bool enabled;
  final void Function(String) onStart;
  final VoidCallback onStop;

  const _DirectionalButton({
    required this.icon,
    required this.command,
    required this.isActive,
    required this.enabled,
    required this.onStart,
    required this.onStop,
  });

  @override
  Widget build(BuildContext context) {
    const double size = 82;

    return Listener(
      onPointerDown: enabled ? (_) => onStart(command) : null,
      onPointerUp: enabled ? (_) => onStop() : null,
      onPointerCancel: enabled ? (_) => onStop() : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isActive
                ? [
                    const Color(0xFF00D4FF).withValues(alpha: 0.45),
                    const Color(0xFF0091EA).withValues(alpha: 0.35),
                  ]
                : enabled
                ? [const Color(0xFF1A2540), const Color(0xFF111B30)]
                : [const Color(0xFF0F1520), const Color(0xFF0A0E18)],
          ),
          border: Border.all(
            color: isActive
                ? const Color(0xFF00D4FF).withValues(alpha: 0.7)
                : enabled
                ? const Color(0xFF00D4FF).withValues(alpha: 0.15)
                : Colors.white.withValues(alpha: 0.04),
            width: isActive ? 2 : 1.2,
          ),
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: const Color(0xFF00D4FF).withValues(alpha: 0.35),
                    blurRadius: 24,
                    spreadRadius: -4,
                  ),
                ]
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.3),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
        ),
        child: Icon(
          icon,
          size: 40,
          color: isActive
              ? Colors.white
              : enabled
              ? const Color(0xFF00D4FF).withValues(alpha: 0.7)
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
//  Speed Adjustment Button
// ═══════════════════════════════════════════════════════════════════════════════

class _SpeedButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final String heroTag;

  const _SpeedButton({
    required this.icon,
    required this.onPressed,
    required this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: enabled ? const Color(0xFF1A2540) : const Color(0xFF0F1520),
          border: Border.all(
            color: enabled
                ? const Color(0xFF00D4FF).withValues(alpha: 0.2)
                : Colors.white.withValues(alpha: 0.04),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.25),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Icon(
          icon,
          size: 26,
          color: enabled
              ? const Color(0xFF00D4FF)
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
//  AnimatedBuilder helper (thin wrapper around AnimatedBuilder)
// ═══════════════════════════════════════════════════════════════════════════════
// Flutter already provides AnimatedBuilder, so no custom code needed here.

import 'dart:convert';
import 'dart:io';

import 'package:myfarm_shared/myfarm_shared.dart';

/// Identified role of an ESP32 board currently plugged into a Workstation USB port.
enum UsbBoardRole {
  gateway,
  fieldNode,
  busy,
  unprovisioned;

  String get displayName => switch (this) {
        UsbBoardRole.gateway => 'Mesh Gateway (Active — Protected)',
        UsbBoardRole.fieldNode => 'Field Sensor / Valve Node',
        UsbBoardRole.busy => 'Busy (In Use by Another Process)',
        UsbBoardRole.unprovisioned => 'New / Unprovisioned ESP32',
      };
}

class ProbedUsbPort {
  final String port;
  final UsbBoardRole role;
  final String? macAddress;
  final String? assetId;

  const ProbedUsbPort({
    required this.port,
    required this.role,
    this.macAddress,
    this.assetId,
  });

  bool get isGateway => role == UsbBoardRole.gateway;
  bool get isBusy => role == UsbBoardRole.busy;

  String get label {
    final macPart = macAddress != null ? ' • $macAddress' : '';
    return '$port — ${role.displayName}$macPart';
  }
}

enum GatewayHealthLevel {
  healthy,
  degraded,
  offline;

  String get label => switch (this) {
        GatewayHealthLevel.healthy => 'Healthy',
        GatewayHealthLevel.degraded => 'Degraded',
        GatewayHealthLevel.offline => 'Offline',
      };
}

/// Snapshot returned by [Esp32NodeProvisioner.checkGatewayHealth] and
/// [Esp32NodeProvisioner.checkAllGatewaysHealth].
class GatewayHealthStatus {
  final GatewayHealthLevel level;
  final String? gatewayId;
  final String? name;
  final String? zone;
  final String protocol;
  final String? port;
  final String? macAddress;
  final int? channel;
  final bool mqttConnected;
  final int nodesSeen;
  final int packetsReceived;
  final DateTime? lastHeartbeatAt;
  final DateTime? lastPacketAt;
  final DateTime checkedAt;
  final String detail;

  const GatewayHealthStatus({
    required this.level,
    this.gatewayId,
    this.name,
    this.zone,
    this.protocol = 'espnow',
    this.port,
    this.macAddress,
    this.channel,
    this.mqttConnected = false,
    this.nodesSeen = 0,
    this.packetsReceived = 0,
    this.lastHeartbeatAt,
    this.lastPacketAt,
    required this.checkedAt,
    required this.detail,
  });
}

/// Result returned once an ESP32 node (Field Sensor/Valve OR Mesh Root Gateway)
/// has been flashed over USB and responded back with its MAC address and
/// live handshake values.
class NodeRegistrationHandshake {
  final String port;
  final String macAddress;
  final String assetId;
  final bool isGateway;
  final Map<String, dynamic> initialReadings;
  final String? i2cSummary;

  const NodeRegistrationHandshake({
    required this.port,
    required this.macAddress,
    required this.assetId,
    this.isGateway = false,
    required this.initialReadings,
    this.i2cSummary,
  });

  String get readingsSummary {
    if (isGateway) {
      final ch = initialReadings['channel'] ?? 1;
      return 'Mesh Root Gateway Active (Ch $ch)';
    }
    final parts = <String>[];
    if (initialReadings['soil_moisture'] != null) {
      parts.add('Soil ${initialReadings['soil_moisture']}%');
    }
    if (initialReadings['humidity'] != null) {
      parts.add('Humidity ${initialReadings['humidity']}%');
    }
    if (initialReadings['temp_c'] != null) {
      parts.add('Temp ${initialReadings['temp_c']}°C');
    }
    if (initialReadings['lux'] != null) {
      parts.add('Light ${initialReadings['lux']} lx');
    }
    if (initialReadings['valve_state'] != null) {
      parts.add('Valve ${initialReadings['valve_state']}');
    }
    return parts.isEmpty ? 'Connected (no sensor values yet)' : parts.join(' • ');
  }
}

/// Provisions ESP32 Field Nodes and the Workstation's USB Mesh Root Gateway:
/// 1. Probes `/dev/ttyUSB*` & `/dev/ttyACM*` (without resetting running boards)
///    to distinguish the **Mesh Root Gateway** from **Field Nodes** and new boards.
/// 2. Protects the active Mesh Gateway port from being accidentally overwritten
///    when registering a Field Sensor / Valve Node.
/// 3. Compiles & flashes firmware via `arduino-cli`, then waits for the board to
///    respond with its hardware **MAC ID** and live **sensor / gateway handshake**.
class Esp32NodeProvisioner {
  static List<String> listSerialPorts() {
    if (!Platform.isLinux) return const [];
    final dev = Directory('/dev');
    if (!dev.existsSync()) return const [];
    final ports = dev
        .listSync()
        .map((e) => e.path)
        .where(
          (p) => p.startsWith('/dev/ttyUSB') || p.startsWith('/dev/ttyACM'),
        )
        .toList()
      ..sort();
    return ports;
  }

  /// Non-destructively probes each connected USB serial port:
  /// 1. Attempts non-blocking `flock(LOCK_EX | LOCK_NB)`; if locked by the
  ///    running `myfarm-mesh-gateway.service` (or another process), marks it
  ///    [UsbBoardRole.busy] without touching or interrupting the port.
  /// 2. On free ports, sends `PING\n` without resetting the board to identify
  ///    already-flashed Gateways, Field Nodes, or blank ESP32s.
  static Future<List<ProbedUsbPort>> probeSerialPorts({
    Set<String> knownGatewayMacs = const {},
  }) async {
    final ports = listSerialPorts();
    if (ports.isEmpty) return const [];

    const pyProbe = r'''
import sys, os, termios, fcntl, struct, time, select, json

port = sys.argv[1]
fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
try:
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print(json.dumps({"kind": "busy"}))
        sys.exit(0)

    attrs = termios.tcgetattr(fd)
    attrs[0] = attrs[1] = attrs[3] = 0
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[4] = attrs[5] = termios.B115200
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    TIOCM_DTR, TIOCM_RTS = 0x002, 0x004
    fcntl.ioctl(fd, termios.TIOCMBIC, struct.pack('I', TIOCM_DTR | TIOCM_RTS))

    try:
        os.write(fd, b"PING\n")
    except Exception:
        pass

    deadline = time.time() + 1.4
    buf = ""
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.25)
        if not r:
            continue
        chunk = os.read(fd, 1024).decode("utf-8", errors="ignore")
        if not chunk:
            continue
        buf += chunk
        while "\n" in buf:
            line, buf = buf.split("\n", 1)
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                doc = json.loads(line)
            except Exception:
                continue
            kind = doc.get("kind")
            if kind in ("gateway_hello", "sensor"):
                print(json.dumps(doc))
                sys.exit(0)
    print("{}")
finally:
    os.close(fd)
''';

    final results = <ProbedUsbPort>[];
    for (final port in ports) {
      try {
        final res = await Process.run('python3', ['-c', pyProbe, port]);
        if (res.exitCode == 0) {
          final raw = (res.stdout as String).trim();
          final doc = raw.isNotEmpty
              ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
              : <String, dynamic>{};
          final kind = doc['kind'] as String?;
          final roleStr = doc['role'] as String?;
          final mac = doc['mac'] as String?;
          final assetId = doc['assetId'] as String?;

          if (kind == 'busy') {
            results.add(ProbedUsbPort(port: port, role: UsbBoardRole.busy));
          } else if (kind == 'gateway_hello' ||
              roleStr == 'mesh_gateway' ||
              (mac != null && knownGatewayMacs.contains(mac))) {
            results.add(
              ProbedUsbPort(
                port: port,
                role: UsbBoardRole.gateway,
                macAddress: mac,
                assetId: assetId,
              ),
            );
          } else if (kind == 'sensor' || roleStr == 'field_node') {
            results.add(
              ProbedUsbPort(
                port: port,
                role: UsbBoardRole.fieldNode,
                macAddress: mac,
                assetId: assetId,
              ),
            );
          } else {
            results.add(
              ProbedUsbPort(
                port: port,
                role: UsbBoardRole.unprovisioned,
              ),
            );
          }
        } else {
          results.add(
            ProbedUsbPort(port: port, role: UsbBoardRole.unprovisioned),
          );
        }
      } catch (_) {
        results.add(
          ProbedUsbPort(port: port, role: UsbBoardRole.unprovisioned),
        );
      }
    }
    return results;
  }

  /// Pure read-only async health check for all farm Mesh/IoT Gateways over
  /// Mosquitto MQTT (`myfarm/+/gateway/+/heartbeat` and legacy
  /// `myfarm/+/gateway/heartbeat`, retained).
  static Future<List<GatewayHealthStatus>> checkAllGatewaysHealth({
    String mqttHost = '127.0.0.1',
    int mqttPort = 1883,
    Set<String> knownGatewayMacs = const {},
  }) async {
    final now = DateTime.now().toUtc();
    try {
      final states = await _fetchRetainedMqttHeartbeats(
        host: mqttHost,
        port: mqttPort,
      );
      if (states.isEmpty) {
        return [
          GatewayHealthStatus(
            level: GatewayHealthLevel.offline,
            mqttConnected: true,
            checkedAt: now,
            detail:
                'Mosquitto ($mqttHost:$mqttPort) reachable, but no Gateway heartbeat published yet.',
          ),
        ];
      }

      final results = states
          .map((state) => _statusFromHeartbeat(state, now))
          .toList();
      results.sort((a, b) {
        final levelCmp = a.level.index.compareTo(b.level.index);
        if (levelCmp != 0) return levelCmp;
        return (a.name ?? a.gatewayId ?? '').compareTo(
          b.name ?? b.gatewayId ?? '',
        );
      });
      return results;
    } on SocketException {
      return [
        GatewayHealthStatus(
          level: GatewayHealthLevel.offline,
          mqttConnected: false,
          checkedAt: now,
          detail: 'Mosquitto MQTT broker unreachable at $mqttHost:$mqttPort.',
        ),
      ];
    } catch (e) {
      return [
        GatewayHealthStatus(
          level: GatewayHealthLevel.offline,
          mqttConnected: false,
          checkedAt: now,
          detail: 'Gateway health check failed: $e',
        ),
      ];
    }
  }

  /// Backward-compatible single-gateway summary check.
  static Future<GatewayHealthStatus> checkGatewayHealth({
    String mqttHost = '127.0.0.1',
    int mqttPort = 1883,
    Set<String> knownGatewayMacs = const {},
  }) async {
    final all = await checkAllGatewaysHealth(
      mqttHost: mqttHost,
      mqttPort: mqttPort,
      knownGatewayMacs: knownGatewayMacs,
    );
    return all.first;
  }

  static GatewayHealthStatus _statusFromHeartbeat(
    Map<String, dynamic> state,
    DateTime now,
  ) {
    final status = state['status'] as String? ?? 'offline';
    final gatewayId = state['gatewayId'] as String?;
    final name = state['name'] as String?;
    final zone = state['zone'] as String?;
    final protocol = (state['protocol'] as String?) ?? 'espnow';
    final port = state['port'] as String?;
    final mac = state['mac'] as String?;
    final channel = (state['channel'] as num?)?.toInt();
    final nodesSeen = (state['nodesSeen'] as num?)?.toInt() ?? 0;
    final packetsReceived = (state['packetsReceived'] as num?)?.toInt() ?? 0;
    final lastHb = state['lastHeartbeatAt'] != null
        ? DateTime.tryParse(state['lastHeartbeatAt'] as String)?.toUtc()
        : null;
    final lastPkt = state['lastPacketAt'] != null
        ? DateTime.tryParse(state['lastPacketAt'] as String)?.toUtc()
        : null;

    if (status != 'online') {
      return GatewayHealthStatus(
        level: GatewayHealthLevel.offline,
        gatewayId: gatewayId,
        name: name,
        zone: zone,
        protocol: protocol,
        port: port,
        macAddress: mac,
        channel: channel,
        mqttConnected: true,
        nodesSeen: nodesSeen,
        packetsReceived: packetsReceived,
        lastHeartbeatAt: lastHb,
        lastPacketAt: lastPkt,
        checkedAt: now,
        detail:
            'Gateway offline (${state['reason'] ?? 'disconnected'}) • MQTT OK',
      );
    }

    final hbAgeSec = lastHb != null ? now.difference(lastHb).inSeconds : null;
    final hbFresh = hbAgeSec != null && hbAgeSec <= 15;
    final pktLabel = lastPkt != null
        ? '${now.difference(lastPkt).inSeconds}s ago'
        : 'none yet';

    if (hbFresh) {
      return GatewayHealthStatus(
        level: GatewayHealthLevel.healthy,
        gatewayId: gatewayId,
        name: name,
        zone: zone,
        protocol: protocol,
        port: port,
        macAddress: mac,
        channel: channel,
        mqttConnected: true,
        nodesSeen: nodesSeen,
        packetsReceived: packetsReceived,
        lastHeartbeatAt: lastHb,
        lastPacketAt: lastPkt,
        checkedAt: now,
        detail:
            '${port ?? protocol.toUpperCase()}${mac != null ? ' • $mac' : ''} • Heartbeat ${hbAgeSec}s ago • $packetsReceived pkt(s) ($nodesSeen node(s), last pkt: $pktLabel) • MQTT OK',
      );
    }

    return GatewayHealthStatus(
      level: GatewayHealthLevel.degraded,
      gatewayId: gatewayId,
      name: name,
      zone: zone,
      protocol: protocol,
      port: port,
      macAddress: mac,
      channel: channel,
      mqttConnected: true,
      nodesSeen: nodesSeen,
      packetsReceived: packetsReceived,
      lastHeartbeatAt: lastHb,
      lastPacketAt: lastPkt,
      checkedAt: now,
      detail:
          'Heartbeat stale (${hbAgeSec ?? '?'}s) on ${port ?? protocol.toUpperCase()} • $packetsReceived pkt(s) received (last pkt: $pktLabel)',
    );
  }

  /// Minimal zero-dependency MQTT v3.1.1 reader that fetches all retained
  /// `myfarm/+/gateway/+/heartbeat` and legacy `myfarm/+/gateway/heartbeat`
  /// payloads directly from Mosquitto over TCP.
  static Future<List<Map<String, dynamic>>> _fetchRetainedMqttHeartbeats({
    required String host,
    required int port,
  }) async {
    final socket = await Socket.connect(
      host,
      port,
      timeout: const Duration(seconds: 2),
    );
    try {
      // 1. MQTT CONNECT (v3.1.1, clean session, unique clientId)
      final clientId = utf8.encode(
        'myfarm_hc_${DateTime.now().microsecondsSinceEpoch % 100000}',
      );
      final connectPayload = <int>[
        0x00, 0x04, ...utf8.encode('MQTT'), // protocol name
        0x04, // protocol level 4 (3.1.1)
        0x02, // clean session
        0x00, 0x0A, // keepalive 10s
        (clientId.length >> 8) & 0xFF, clientId.length & 0xFF, ...clientId,
      ];
      socket.add([0x10, connectPayload.length, ...connectPayload]);

      // 2. MQTT SUBSCRIBE to both multi-gateway and legacy heartbeat topics
      final multiTopic = utf8.encode('myfarm/+/gateway/+/heartbeat');
      final legacyTopic = utf8.encode('myfarm/+/gateway/heartbeat');
      final subPayload = <int>[
        0x00, 0x01, // packet id = 1
        (multiTopic.length >> 8) & 0xFF, multiTopic.length & 0xFF,
        ...multiTopic,
        0x00, // QoS 0
        (legacyTopic.length >> 8) & 0xFF, legacyTopic.length & 0xFF,
        ...legacyTopic,
        0x00, // QoS 0
      ];
      socket.add([0x82, subPayload.length, ...subPayload]);
      await socket.flush();

      // 3. Collect all retained PUBLISH packets within a short window
      final buf = <int>[];
      await for (final chunk in socket.timeout(
        const Duration(milliseconds: 600),
        onTimeout: (sink) => sink.close(),
      )) {
        buf.addAll(chunk);
      }
      return _extractAllMqttPublishJson(buf);
    } finally {
      try {
        socket.add(const [0xE0, 0x00]); // DISCONNECT
        await socket.close();
      } catch (_) {}
    }
  }

  static List<Map<String, dynamic>> _extractAllMqttPublishJson(List<int> buf) {
    final byKey = <String, Map<String, dynamic>>{};
    var i = 0;
    while (i + 2 <= buf.length) {
      final header = buf[i++];
      final packetType = (header >> 4) & 0x0F;
      var mult = 1;
      var remLen = 0;
      while (i < buf.length) {
        final b = buf[i++];
        remLen += (b & 0x7F) * mult;
        if ((b & 0x80) == 0) break;
        mult *= 128;
      }
      if (i + remLen > buf.length) break;
      final end = i + remLen;
      if (packetType == 3 && i + 2 <= end) {
        final topicLen = (buf[i] << 8) | buf[i + 1];
        final topicStart = i + 2;
        final topicEnd = topicStart + topicLen;
        var payloadStart = topicEnd;
        final qos = (header >> 1) & 0x03;
        if (qos > 0) payloadStart += 2;
        if (topicEnd <= end && payloadStart < end) {
          final topic = utf8.decode(
            buf.sublist(topicStart, topicEnd),
            allowMalformed: true,
          );
          final text = utf8.decode(
            buf.sublist(payloadStart, end),
            allowMalformed: true,
          );
          try {
            final decoded = jsonDecode(text);
            if (decoded is Map<String, dynamic>) {
              final key =
                  (decoded['gatewayId'] as String?) ??
                  (decoded['mac'] as String?) ??
                  topic;
              byKey[key] = decoded;
            }
          } catch (_) {}
        }
      }
      i = end;
    }
    return byKey.values.toList();
  }

  static String? _findArduinoCli() {
    final home = Platform.environment['HOME'] ?? '';
    final candidates = [
      '$home/.local/bin/arduino-cli',
      '/usr/local/bin/arduino-cli',
      '/usr/bin/arduino-cli',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  static String? _findSketchDir({required bool asGateway}) {
    final folder = asGateway ? 'usb_mesh_gateway' : 'myfarm_field_node';
    final cwd = Directory.current.path;
    final candidates = [
      '$cwd/deployment/esp32_mesh/$folder',
      '/opt/myfarm/deployment/esp32_mesh/$folder',
    ];
    for (final c in candidates) {
      if (Directory(c).existsSync()) return c;
    }
    return null;
  }

  /// Compiles & flashes either a Field Node or the USB Mesh Root Gateway onto
  /// [port], then waits for the board to reply with its MAC ID and live handshake.
  static Future<NodeRegistrationHandshake> flashAndVerify({
    required String port,
    required String farmId,
    required String assetId,
    required String locationNodeId,
    required bool isTHigrow,
    required bool hasValveRelay,
    bool asGateway = false,
    void Function(String stepMessage)? onProgress,
    int handshakeTimeoutSeconds = 16,
  }) async {
    final cli = _findArduinoCli();
    if (cli == null) {
      throw StateError(
        'arduino-cli not found. Run deployment/install_workstation.sh or install arduino-cli in ~/.local/bin.',
      );
    }
    final sketchDir = _findSketchDir(asGateway: asGateway);
    if (sketchDir == null) {
      throw StateError(
        'ESP32 firmware sketch not found for ${asGateway ? 'usb_mesh_gateway' : 'myfarm_field_node'}.',
      );
    }

    final extraFlags = asGateway
        ? '-DMYFARM_FARM_ID=\\"$farmId\\"'
        : [
            '-DMYFARM_FARM_ID=\\"$farmId\\"',
            '-DMYFARM_ASSET_ID=\\"$assetId\\"',
            '-DMYFARM_LOCATION_ID=\\"$locationNodeId\\"',
            '-DIS_T_HIGROW=${isTHigrow ? 1 : 0}',
            '-DHAS_VALVE_RELAY=${hasValveRelay ? 1 : 0}',
          ].join(' ');

    onProgress?.call(
      '1/3 Compiling ${asGateway ? 'Mesh Root Gateway' : 'Field Node'} firmware...',
    );
    farmLog.i('Compiling ESP32 (${asGateway ? 'gateway' : assetId}) with $extraFlags');
    final compileRes = await Process.run(cli, [
      'compile',
      '--fqbn',
      'esp32:esp32:esp32',
      '--build-property',
      'compiler.cpp.extra_flags=$extraFlags',
      sketchDir,
    ]);
    if (compileRes.exitCode != 0) {
      final err = (compileRes.stderr as String).trim();
      throw StateError('Firmware compile failed:\n$err');
    }

    onProgress?.call('2/3 Flashing firmware to $port...');
    farmLog.i('Uploading ESP32 firmware to $port');
    final uploadRes = await Process.run(cli, [
      'upload',
      '-p',
      port,
      '--fqbn',
      'esp32:esp32:esp32',
      sketchDir,
    ]);
    if (uploadRes.exitCode != 0) {
      final err = (uploadRes.stderr as String).trim();
      throw StateError('Firmware upload to $port failed:\n$err');
    }

    onProgress?.call(
      asGateway
          ? '3/3 Waiting for Mesh Gateway MAC ID & heartbeat...'
          : '3/3 Waiting for node MAC ID & live sensor values...',
    );
    final handshake = await _waitForHandshake(
      port: port,
      expectedAssetId: assetId,
      asGateway: asGateway,
      timeoutSeconds: handshakeTimeoutSeconds,
    );
    farmLog.i(
      'ESP32 registered (gateway=$asGateway): assetId=$assetId mac=${handshake.macAddress} summary=${handshake.readingsSummary}',
    );
    return handshake;
  }

  static Future<NodeRegistrationHandshake> _waitForHandshake({
    required String port,
    required String expectedAssetId,
    required bool asGateway,
    required int timeoutSeconds,
  }) async {
    const pyScript = r'''
import sys, os, termios, fcntl, struct, time, select, json

port = sys.argv[1]
timeout_s = int(sys.argv[2])
expected_kind = sys.argv[3]

fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
try:
    attrs = termios.tcgetattr(fd)
    attrs[0] = attrs[1] = attrs[3] = 0
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[4] = attrs[5] = termios.B115200
    termios.tcsetattr(fd, termios.TCSANOW, attrs)

    TIOCM_DTR, TIOCM_RTS = 0x002, 0x004
    fcntl.ioctl(fd, termios.TIOCMBIC, struct.pack('I', TIOCM_DTR | TIOCM_RTS))
    time.sleep(0.05)
    fcntl.ioctl(fd, termios.TIOCMBIS, struct.pack('I', TIOCM_RTS))
    time.sleep(0.1)
    fcntl.ioctl(fd, termios.TIOCMBIC, struct.pack('I', TIOCM_RTS))

    deadline = time.time() + timeout_s
    buf = ""
    i2c_info = None
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.4)
        if not r:
            continue
        chunk = os.read(fd, 1024).decode("utf-8", errors="ignore")
        if not chunk:
            continue
        buf += chunk
        while "\n" in buf:
            line, buf = buf.split("\n", 1)
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                doc = json.loads(line)
            except Exception:
                continue
            if doc.get("kind") == "boot_i2c":
                i2c_info = doc
            elif doc.get("kind") == expected_kind and doc.get("mac"):
                print(json.dumps({"payload": doc, "boot_i2c": i2c_info}))
                sys.exit(0)
    sys.exit(2)
finally:
    os.close(fd)
''';

    final res = await Process.run('python3', [
      '-c',
      pyScript,
      port,
      timeoutSeconds.toString(),
      asGateway ? 'gateway_hello' : 'sensor',
    ]);

    if (res.exitCode != 0) {
      throw StateError(
        'Timed out waiting for ${asGateway ? 'gateway_hello' : 'sensor'} handshake on $port.',
      );
    }

    final decoded =
        jsonDecode((res.stdout as String).trim()) as Map<String, dynamic>;
    final payload = Map<String, dynamic>.from(decoded['payload'] as Map);
    final bootI2c = decoded['boot_i2c'] is Map
        ? Map<String, dynamic>.from(decoded['boot_i2c'] as Map)
        : null;

    return NodeRegistrationHandshake(
      port: port,
      macAddress: payload['mac'] as String? ?? 'UNKNOWN',
      assetId: payload['assetId'] as String? ?? expectedAssetId,
      isGateway: asGateway,
      initialReadings: payload,
      i2cSummary: bootI2c?['i2c_addrs'] as String?,
    );
  }
}

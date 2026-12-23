import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'obd_service.dart';

class ObdBackgroundService extends ChangeNotifier {
  ObdBackgroundService._();

  static final ObdBackgroundService instance = ObdBackgroundService._();

  final ObdService _obd = ObdService();
  final Set<String> _enabledPidCommands = {};

  Timer? _pollTimer;
  Timer? _keepAliveTimer;
  bool _started = false;
  bool _connected = false;
  bool _communicating = false;
  bool _userStopped = false;
  bool _pollInFlight = false;
  int _pollIndex = 0;

  String _status = 'OBD aguardando';
  String _rpm = '--';
  String _speed = '--';
  String _temperature = '--';
  String _load = '--';
  String _throttle = '--';
  String _moduleVoltage = '--';
  String _fuelLevel = '--';
  String _map = '--';
  String _intakeTemperature = '--';
  String _shortFuelTrim = '--';
  String _longFuelTrim = '--';
  String _maf = '--';
  String _timingAdvance = '--';
  String _o2Sensor1 = '--';
  String _o2Sensor2 = '--';
  String _fuelRate = '--';
  String _calculatedConsumption = '--';
  String _consumptionSource = 'Aguardando dados';
  double? _filteredFuelPercent;
  double? _mapKpa;
  double? _intakeTemperatureC;
  double? _shortFuelTrimPercent;
  double? _longFuelTrimPercent;
  double? _lambdaValue;
  double? _mafGramsPerSecond;
  final List<double> _fuelSamples = <double>[];
  String _lastResponse = '--';

  static const List<String> _startupSequence = ['ATSP6', '0100'];
  static const List<String> _automaticPidSequence = [
    '010C',
    '010D',
    '0105',
    '0104',
    '010B',
    '010F',
    '0110',
    '0106',
    '0107',
    '0144',
    '012F',
  ];

  bool get connected => _connected;
  bool get communicating => _communicating;
  String get status => _status;
  String get rpm => _rpm;
  String get speed => _speed;
  String get temperature => _temperature;
  String get load => _load;
  String get throttle => _throttle;
  String get moduleVoltage => _moduleVoltage;
  String get fuelLevel => _fuelLevel;
  String get map => _map;
  String get intakeTemperature => _intakeTemperature;
  String get shortFuelTrim => _shortFuelTrim;
  String get longFuelTrim => _longFuelTrim;
  String get maf => _maf;
  String get timingAdvance => _timingAdvance;
  String get o2Sensor1 => _o2Sensor1;
  String get o2Sensor2 => _o2Sensor2;
  String get fuelRate => _fuelRate;
  String get calculatedConsumption => _calculatedConsumption;
  String get consumptionSource => _consumptionSource;
  String get lastResponse => _lastResponse;
  Set<String> get enabledPidCommands =>
      Set<String>.unmodifiable(_enabledPidCommands);

  Future<void> ensureStarted({bool force = false}) async {
    if (_userStopped && !force) return;
    if (_started && !force) return;
    if (_communicating) return;
    _started = true;
    if (force) _userStopped = false;

    final prefs = await SharedPreferences.getInstance();
    final address = prefs.getString('last_elm327_address');
    if (address == null || address.trim().isEmpty) {
      _status = 'Nenhum ELM salvo para conexão automática';
      notifyListeners();
      return;
    }

    final nativeConnected = await _obd.isConnected();
    if (nativeConnected) {
      _connected = true;
      _status = 'Sessao OBD mantida em segundo plano';
      _startKeepAlive();
      if (_enabledPidCommands.isEmpty) {
        _enabledPidCommands.addAll(_automaticPidSequence);
      }
      _startPolling();
      notifyListeners();
      return;
    }

    await _connectAndStart(address.trim());
  }

  Future<void> resumeExistingSession() async {
    if (_userStopped || _communicating) return;
    final nativeConnected = await _obd.isConnected();
    if (!nativeConnected) return;
    _started = true;
    _connected = true;
    _status = 'Sessao OBD ativa';
    if (_enabledPidCommands.isEmpty) {
      _enabledPidCommands.addAll(_automaticPidSequence);
    }
    _startKeepAlive();
    _startPolling();
    notifyListeners();
  }

  Future<void> stop() async {
    _userStopped = true;
    _started = false;
    _connected = false;
    _communicating = false;
    _enabledPidCommands.clear();
    _pollTimer?.cancel();
    _pollTimer = null;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    await _obd.disconnect();
    _status = 'OBD parado pelo usuário';
    notifyListeners();
  }

  Future<void> _connectAndStart(String address) async {
    if (_userStopped || _communicating) return;
    _communicating = true;
    _status = 'Conectando ELM327 em segundo plano';
    notifyListeners();

    try {
      await _obd.requestPermissions();
      await _obd.connectByAddress(address);
      _connected = true;
      _status = 'ELM327 conectado em segundo plano';
      _startKeepAlive();
      notifyListeners();
      await _runStartup();
    } catch (error) {
      _connected = false;
      _status = 'Falha ao manter ELM327: $error';
      _stopTimers();
      notifyListeners();
    } finally {
      _communicating = false;
      notifyListeners();
    }
  }

  Future<void> _runStartup() async {
    if (!_connected || _userStopped) return;
    _communicating = true;
    _enabledPidCommands.clear();
    _pollTimer?.cancel();
    _pollTimer = null;
    notifyListeners();

    var pidCheckOk = false;
    for (final command in _startupSequence) {
      if (!_connected || _userStopped) break;
      final result = await _sendOnce(command);
      if (command == '0100') {
        pidCheckOk = result != null &&
            result.success &&
            _hasPositivePidResponse(result.response);
      }
      await Future<void>.delayed(const Duration(milliseconds: 900));
    }

    if (!pidCheckOk || !_connected || _userStopped) {
      _communicating = false;
      _status = pidCheckOk
          ? 'Inicializacao OBD interrompida'
          : '0100 não confirmou PIDs';
      notifyListeners();
      return;
    }

    _status = 'Ativando PIDs em segundo plano';
    notifyListeners();
    for (final command in _automaticPidSequence) {
      if (!_connected || _userStopped) break;
      final result = await _sendOnce(command);
      if (result != null && result.success && !result.shouldStopLoop) {
        _enabledPidCommands.add(command);
      }
      await Future<void>.delayed(const Duration(milliseconds: 900));
    }

    _communicating = false;
    _status = _enabledPidCommands.isEmpty
        ? 'Sem PIDs para leitura continua'
        : 'Leitura OBD em segundo plano';
    _startPolling();
    notifyListeners();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!_connected || _enabledPidCommands.isEmpty || _userStopped) return;
    // ELM327s simples travam quando recebem comandos antes de terminar a
    // resposta anterior. Uma requisição por vez e intervalo conservador.
    _scheduleNextPoll();
  }

  void _scheduleNextPoll() {
    if (!_connected ||
        _communicating ||
        _pollInFlight ||
        _enabledPidCommands.isEmpty ||
        _userStopped) {
      return;
    }
    _pollTimer = Timer(const Duration(milliseconds: 1200), () async {
      _pollTimer = null;
      if (!_connected ||
          _communicating ||
          _pollInFlight ||
          _enabledPidCommands.isEmpty) return;
      final commands = _enabledPidCommands.toList(growable: false);
      final command = commands[_pollIndex % commands.length];
      _pollIndex++;
      _pollInFlight = true;
      try {
        await _sendOnce(command);
      } finally {
        _pollInFlight = false;
        _scheduleNextPoll();
      }
    });
  }

  void setPidEnabled(String command, bool enabled) {
    if (enabled) {
      _enabledPidCommands.add(command);
    } else {
      _enabledPidCommands.remove(command);
    }
    _startPolling();
    notifyListeners();
  }

  void _startKeepAlive() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer.periodic(const Duration(seconds: 18), (_) async {
      if (!_connected || _communicating || _enabledPidCommands.isNotEmpty) {
        return;
      }
      final result = await _obd.sendCommand('AT');
      if (result.success) return;
      _connected = false;
      _status = 'ELM327 caiu no keep-alive';
      _stopTimers();
      notifyListeners();
    });
  }

  void _stopTimers() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
  }

  Future<ObdCommandResult?> _sendOnce(String command) async {
    if (!_connected) return null;
    final result = await _obd.sendCommand(command);
    final response = result.success ? result.response : (result.error ?? '');
    _lastResponse = response.isEmpty ? 'Sem resposta' : response;
    _applyResponse(command, response);
    if (!result.success &&
        response.toUpperCase().contains('ELM327 NAO CONECTADO')) {
      _connected = false;
      _status = 'ELM327 desconectado';
      _stopTimers();
    }
    if (result.shouldStopLoop) {
      _enabledPidCommands.remove(command);
    }
    notifyListeners();
    return result;
  }

  void _applyResponse(String command, String response) {
    final bytes = _hexBytes(response.toUpperCase());
    if (bytes.length < 2) return;
    switch (command) {
      case '010C':
        if (bytes.length >= 4 && bytes[0] == 0x41 && bytes[1] == 0x0C) {
          final a = bytes[2];
          final b = bytes[3];
          _rpm = (((a * 256) + b) / 4).toStringAsFixed(0);
        }
        break;
      case '010D':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x0D) {
          _speed = '${bytes[2]}';
        }
        break;
      case '0105':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x05) {
          _temperature = '${bytes[2] - 40}';
        }
        break;
      case '0104':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x04) {
          _load = (bytes[2] * 100 / 255).toStringAsFixed(1);
        }
        break;
      case '010B':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x0B) {
          _mapKpa = bytes[2].toDouble();
          _map = _mapKpa!.toStringAsFixed(0);
        }
        break;
      case '010F':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x0F) {
          _intakeTemperatureC = bytes[2] - 40.0;
          _intakeTemperature = _intakeTemperatureC!.toStringAsFixed(0);
        }
        break;
      case '0110':
        if (bytes.length >= 4 && bytes[0] == 0x41 && bytes[1] == 0x10) {
          _mafGramsPerSecond = ((bytes[2] * 256) + bytes[3]) / 100.0;
          _maf = _mafGramsPerSecond!.toStringAsFixed(2);
        }
        break;
      case '010E':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x0E) {
          _timingAdvance = (bytes[2] / 2 - 64).toStringAsFixed(1);
        }
        break;
      case '0114':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x14) {
          _o2Sensor1 = (bytes[2] * 0.005).toStringAsFixed(3);
        }
        break;
      case '0115':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x15) {
          _o2Sensor2 = (bytes[2] * 0.005).toStringAsFixed(3);
        }
        break;
      case '0106':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x06) {
          _shortFuelTrimPercent = (bytes[2] - 128) * 100 / 128;
          _shortFuelTrim = _shortFuelTrimPercent!.toStringAsFixed(1);
        }
        break;
      case '0107':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x07) {
          _longFuelTrimPercent = (bytes[2] - 128) * 100 / 128;
          _longFuelTrim = _longFuelTrimPercent!.toStringAsFixed(1);
        }
        break;
      case '0144':
        if (bytes.length >= 4 && bytes[0] == 0x41 && bytes[1] == 0x44) {
          final lambda = ((bytes[2] * 256) + bytes[3]) / 32768.0;
          if (lambda.isFinite && lambda >= 0.5 && lambda <= 2.0) {
            _lambdaValue = lambda;
          }
        }
        break;
      case '0111':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x11) {
          _throttle = (bytes[2] * 100 / 255).toStringAsFixed(1);
        }
        break;
      case '0142':
        if (bytes.length >= 4 && bytes[0] == 0x41 && bytes[1] == 0x42) {
          _moduleVoltage =
              (((bytes[2] * 256) + bytes[3]) / 1000).toStringAsFixed(1);
        }
        break;
      case '012F':
        if (bytes.length >= 3 && bytes[0] == 0x41 && bytes[1] == 0x2F) {
          _updateFilteredFuel(bytes[2] * 100 / 255);
        }
        break;
    }
    _recalculateConsumption();
  }

  void _recalculateConsumption() {
    final rpm = double.tryParse(_rpm);
    final speed = double.tryParse(_speed);
    final intakeTemperature = _intakeTemperatureC;
    final mapKpa = _mapKpa;
    if (rpm == null || speed == null || rpm <= 0) {
      return;
    }

    const displacementLiters = 1.0;
    const volumetricEfficiency = 0.82;
    // Perfil fixo do Onix LS 1.0 do usuário: gasolina aditivada, sem uso de
    // etanol. A ECU corrige a mistura pelos trims quando esses PIDs existem.
    const stoichAfr = 14.7;
    const fuelDensityGramsPerLiter = 740.0;
    final trim = ((_shortFuelTrimPercent ?? 0) + (_longFuelTrimPercent ?? 0))
        .clamp(-25.0, 25.0);
    final lambda = _lambdaValue;
    double fuelMassGramsPerSecond;
    if (_mafGramsPerSecond != null && _mafGramsPerSecond! > 0) {
      fuelMassGramsPerSecond = _mafGramsPerSecond! /
          stoichAfr *
          (lambda != null ? 1 / lambda : (1 + trim / 100));
      _consumptionSource =
          lambda != null ? 'MAF + lambda (gasolina)' : 'MAF + trims (gasolina)';
    } else {
      if (intakeTemperature == null || mapKpa == null || mapKpa <= 0) {
        return;
      }
      final airMassGramsPerSecond = mapKpa *
          displacementLiters *
          volumetricEfficiency *
          rpm /
          (120 * 0.287 * (intakeTemperature + 273.15));
      fuelMassGramsPerSecond = airMassGramsPerSecond /
          stoichAfr *
          (lambda != null ? 1 / lambda : (1 + trim / 100));
      _consumptionSource = lambda != null
          ? 'MAP + lambda (gasolina)'
          : 'MAP + IAT + trims (gasolina)';
    }
    final litersPerHour =
        fuelMassGramsPerSecond * 3600 / fuelDensityGramsPerLiter;
    if (!litersPerHour.isFinite || litersPerHour <= 0) return;

    _fuelRate = litersPerHour.toStringAsFixed(2);
    if (speed >= 5) {
      final consumption = speed / litersPerHour;
      if (consumption.isFinite && consumption >= 1 && consumption <= 40) {
        _calculatedConsumption = consumption.toStringAsFixed(1);
      }
    } else {
      _calculatedConsumption = '--';
    }
  }

  // A boia do tanque oscila com curvas, acelerações e inclinações. O PID 2F
  // é uma leitura instantânea, então não deve ser exibido diretamente.
  void _updateFilteredFuel(double rawPercent) {
    final raw = rawPercent.clamp(0.0, 100.0);
    _fuelSamples.add(raw);
    if (_fuelSamples.length > 15) _fuelSamples.removeAt(0);
    final ordered = List<double>.from(_fuelSamples)..sort();
    final median = ordered[ordered.length ~/ 2];
    final previous = _filteredFuelPercent;
    final largeChange = previous != null && (median - previous).abs() > 12;
    final stableNewLevel = _fuelSamples.length >= 10 &&
        _fuelSamples.every((sample) => (sample - median).abs() <= 1.5);
    if (largeChange && !stableNewLevel) return;
    final filtered = previous == null || stableNewLevel
        ? median
        : previous + (median - previous) * 0.03;
    _filteredFuelPercent = filtered;
    _fuelLevel = filtered.toStringAsFixed(1);
    if (!_consumptionSource.contains('MAP')) {
      _consumptionSource = 'OBD + GPS (boia)';
    }
  }

  List<int> _hexBytes(String response) {
    final matches = RegExp(r'\b[0-9A-F]{2}\b').allMatches(response);
    final bytes =
        matches.map((match) => int.parse(match.group(0)!, radix: 16)).toList();
    for (var i = 0; i < bytes.length - 1; i++) {
      if (bytes[i] == 0x41) return bytes.sublist(i);
    }
    return bytes;
  }

  bool _hasPositivePidResponse(String response, {String command = '0100'}) {
    final upper = response.toUpperCase();
    if (upper.contains('NO DATA') ||
        upper.contains('ERROR') ||
        upper.contains('STOPPED') ||
        upper.contains('?')) {
      return false;
    }
    final pid = command.length >= 4 ? command.substring(2, 4) : '00';
    return upper.contains('41 $pid') ||
        upper.replaceAll(' ', '').contains('41$pid');
  }
}

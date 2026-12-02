import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Keeps the host's engine children (scrcpy.exe) from outliving it.
///
/// A Windows Job Object with JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE is the only
/// mechanism that works when the host is *killed* (TerminateProcess, crash,
/// power loss): the kernel closes the job handle on process death and kills
/// every member process. Graceful shutdown additionally calls closeAll().
///
/// Only engine children are assigned to the job — adb.exe is deliberately
/// left out so an adb server shared with other tools survives the app.
class Win32Job {
  Win32Job._();
  static final Win32Job instance = Win32Job._();

  static const _jobObjectExtendedLimitInformation = 9;
  static const _jobObjectLimitKillOnJobClose = 0x2000;
  static const _processTerminate = 0x0001;
  static const _processSetQuota = 0x0100;
  static const _synchronize = 0x200000;

  final _kernel32 = DynamicLibrary.open('kernel32.dll');
  late final _createJobObjectW = _kernel32.lookupFunction<
      _CreateJobObjectWNative, _CreateJobObjectW>('CreateJobObjectW');
  late final _setInformationJobObject = _kernel32.lookupFunction<
      _SetInformationJobObjectNative, _SetInformationJobObject>(
      'SetInformationJobObject');
  late final _assignProcessToJobObject = _kernel32.lookupFunction<
      _AssignProcessToJobObjectNative, _AssignProcessToJobObject>(
      'AssignProcessToJobObject');
  late final _openProcess = _kernel32.lookupFunction<
      _OpenProcessNative, _OpenProcess>('OpenProcess');
  late final _closeHandle =
      _kernel32.lookupFunction<_CloseHandleNative, _CloseHandle>('CloseHandle');

  int? _jobHandle;
  bool get isActive => (_jobHandle ?? 0) != 0;

  bool create() {
    if (!Platform.isWindows) return false;
    if (isActive) return true;
    final name = 'AndroidDesktop-EngineJob'.toNativeUtf16();
    try {
      final handle = _createJobObjectW(0, name.cast());
      if (handle == 0) return false;
      final info = calloc<_ExtendedLimitInfo>();
      try {
        info.ref.basicLimitInformation.limitFlags = _jobObjectLimitKillOnJobClose;
        if (_setInformationJobObject(
                handle, _jobObjectExtendedLimitInformation, info, sizeOf<_ExtendedLimitInfo>()) ==
            0) {
          _closeHandle(handle);
          return false;
        }
      } finally {
        calloc.free(info);
      }
      _jobHandle = handle;
      return true;
    } finally {
      calloc.free(name);
    }
  }

  /// Put a child process (by pid) into the kill-on-close job. Safe to call on
  /// any process; returns false when the assignment failed.
  bool assignChild(int pid) {
    final handle = _jobHandle;
    if (handle == null || handle == 0) return false;
    final process = _openProcess(_processTerminate | _processSetQuota | _synchronize, 0, pid);
    if (process == 0) return false;
    try {
      return _assignProcessToJobObject(handle, process) != 0;
    } finally {
      _closeHandle(process);
    }
  }
}

typedef _CreateJobObjectWNative = IntPtr Function(
    IntPtr lpJobAttributes, Pointer<Utf16> lpName);
typedef _CreateJobObjectW = int Function(
    int lpJobAttributes, Pointer<Utf16> lpName);

typedef _SetInformationJobObjectNative = Int32 Function(
    IntPtr hJob, Int32 infoClass, Pointer lpJobObjectInfo, Uint32 cbInfo);
typedef _SetInformationJobObject = int Function(
    int hJob, int infoClass, Pointer lpJobObjectInfo, int cbInfo);

typedef _AssignProcessToJobObjectNative = Int32 Function(
    IntPtr hJob, IntPtr hProcess);
typedef _AssignProcessToJobObject = int Function(int hJob, int hProcess);

typedef _OpenProcessNative = IntPtr Function(
    Uint32 dwAccess, Int32 inherit, Uint32 pid);
typedef _OpenProcess = int Function(int dwAccess, int inherit, int pid);

typedef _CloseHandleNative = Int32 Function(IntPtr hObject);
typedef _CloseHandle = int Function(int hObject);

final class _BasicLimitInformation extends Struct {
  @Int64()
  external int perProcessUserTimeLimit;

  @Int64()
  external int perJobUserTimeLimit;

  @Uint32()
  external int limitFlags;

  @IntPtr()
  external int minimumWorkingSetSize;

  @IntPtr()
  external int maximumWorkingSetSize;

  @Uint32()
  external int activeProcessLimit;

  @IntPtr()
  external int affinityMask;

  @Uint32()
  external int priorityClass;
}

final class _IoCounters extends Struct {
  @Uint64()
  external int readOperationCount;

  @Uint64()
  external int writeOperationCount;

  @Uint64()
  external int otherOperationCount;

  @Uint64()
  external int readTransferCount;

  @Uint64()
  external int writeTransferCount;

  @Uint64()
  external int otherTransferCount;
}

final class _ExtendedLimitInfo extends Struct {
  external _BasicLimitInformation basicLimitInformation;

  external _IoCounters ioInfo;

  @IntPtr()
  external int processMemoryLimit;

  @IntPtr()
  external int jobMemoryLimit;

  @IntPtr()
  external int peakProcessMemoryUsed;

  @IntPtr()
  external int peakJobMemoryUsed;
}

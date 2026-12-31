import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'win32_window_service.dart';

/// Native Windows "Open file" dialog through comdlg32, so settings can offer a
/// real file picker without adding a plugin dependency.
class Win32FileDialog {
  Win32FileDialog._();

  static final _comdlg32 = DynamicLibrary.open('comdlg32.dll');
  static final _getOpenFileNameW = _comdlg32.lookupFunction<
      _GetOpenFileNameWNative, _GetOpenFileNameW>('GetOpenFileNameW');

  static const _ofnFileMustExist = 0x00001000;
  static const _ofnPathMustExist = 0x00000800;
  static const _ofnExplorer = 0x00080000;
  static const _ofnNoChangeDir = 0x00000008;
  static const _ofnHideReadOnly = 0x00000004;

  /// Non-blocking wrapper around [pickImage]: runs GetOpenFileNameW in a
  /// background isolate while disabling [ownerHwnd] for modal behavior.
  static Future<String?> pickImageAsync({String? title, int? ownerHwnd}) async {
    final owner = ownerHwnd ?? 0;
    if (owner != 0) {
      Win32WindowService.setWindowEnabled(owner, false);
    }
    try {
      return await Isolate.run(() => pickImage(title: title));
    } finally {
      if (owner != 0) {
        Win32WindowService.setWindowEnabled(owner, true);
        Win32WindowService.bringWindowToForeground(owner);
      }
    }
  }

  /// Returns the chosen absolute path, or null when cancelled/failed.
  static String? pickImage({String? title}) {
    // OPENFILENAME filter format: "Description\0*.ext\0...\0\0"
    final filter =
        'Image files\u0000*.png;*.jpg;*.jpeg;*.bmp;*.webp\u0000All files\u0000*.*\u0000\u0000'
            .toNativeUtf16();
    final fileBuffer = calloc<Uint16>(1024);
    fileBuffer.value = 0;
    final titlePtr = (title ?? 'Choose a wallpaper').toNativeUtf16();
    final defExt = 'png'.toNativeUtf16();
    final ofn = calloc<_OpenFileNameW>();
    try {
      ofn.ref
        ..lStructSize = sizeOf<_OpenFileNameW>()
        ..hwndOwner = 0
        ..hInstance = 0
        ..lpstrFilter = filter
        ..lpstrCustomFilter = nullptr
        ..nMaxCustFilter = 0
        ..nFilterIndex = 1
        ..lpstrFile = fileBuffer.cast()
        ..nMaxFile = 1024
        ..lpstrFileTitle = nullptr
        ..nMaxFileTitle = 0
        ..lpstrInitialDir = nullptr
        ..lpstrTitle = titlePtr.cast()
        ..flags = _ofnFileMustExist | _ofnPathMustExist | _ofnExplorer | _ofnNoChangeDir | _ofnHideReadOnly
        ..nFileOffset = 0
        ..nFileExtension = 0
        ..lpstrDefExt = defExt.cast()
        ..lCustData = 0
        ..lpfnHook = nullptr
        ..lpTemplateName = nullptr
        ..pvReserved = nullptr
        ..dwReserved = 0
        ..flagsEx = 0;
      if (_getOpenFileNameW(ofn) == 0) return null;
      return fileBuffer.cast<Utf16>().toDartString();
    } finally {
      calloc.free(ofn);
      calloc.free(fileBuffer);
      calloc.free(filter);
      calloc.free(titlePtr);
      calloc.free(defExt);
    }
  }
}

typedef _GetOpenFileNameWNative = Int32 Function(Pointer<_OpenFileNameW> lpOfn);
typedef _GetOpenFileNameW = int Function(Pointer<_OpenFileNameW> lpOfn);

/// OPENFILENAMEW (commdlg.h). Pointer fields are typed so the GC-tracked
/// pointers above can be assigned directly.
final class _OpenFileNameW extends Struct {
  @Uint32()
  external int lStructSize;

  @IntPtr()
  external int hwndOwner;

  @IntPtr()
  external int hInstance;

  external Pointer<Utf16> lpstrFilter;

  external Pointer<Utf16> lpstrCustomFilter;

  @Uint32()
  external int nMaxCustFilter;

  @Uint32()
  external int nFilterIndex;

  external Pointer<Utf16> lpstrFile;

  @Uint32()
  external int nMaxFile;

  external Pointer<Utf16> lpstrFileTitle;

  @Uint32()
  external int nMaxFileTitle;

  external Pointer<Utf16> lpstrInitialDir;

  external Pointer<Utf16> lpstrTitle;

  @Uint32()
  external int flags;

  @Uint16()
  external int nFileOffset;

  @Uint16()
  external int nFileExtension;

  external Pointer<Utf16> lpstrDefExt;

  @IntPtr()
  external int lCustData;

  external Pointer<NativeFunction<IntPtr Function(IntPtr, Uint32, IntPtr, IntPtr)>> lpfnHook;

  external Pointer<Utf16> lpTemplateName;

  external Pointer<Void> pvReserved;

  @Uint32()
  external int dwReserved;

  @Uint32()
  external int flagsEx;
}

#include "crash_handler.h"

#include <windows.h>
#include <dbghelp.h>
#include <shlobj.h>

#pragma comment(lib, "dbghelp.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "user32.lib")

#include <cstdio>
#include <ctime>

namespace {

// Writes <dir>\crash-<timestamp>.dmp plus a small .txt summary with the
// exception code and faulting module, so launch-path crashes are diagnosable
// without a debugger or admin rights (WER LocalDumps needs HKLM).

wchar_t g_dump_dir[MAX_PATH] = L"";

void BuildDumpDir() {
  wchar_t appdata[MAX_PATH];
  if (FAILED(SHGetFolderPathW(nullptr, CSIDL_LOCAL_APPDATA, nullptr, 0, appdata))) {
    return;
  }
  swprintf_s(g_dump_dir, MAX_PATH, L"%s\\Android Desktop", appdata);
  CreateDirectoryW(g_dump_dir, nullptr);
}

void WriteSummary(EXCEPTION_POINTERS* info, const wchar_t* dump_path) {
  wchar_t path[MAX_PATH];
  swprintf_s(path, MAX_PATH, L"%s\\crash-summary.txt", g_dump_dir);

  EXCEPTION_RECORD* rec = info->ExceptionRecord;
  HMODULE mod = nullptr;
  wchar_t mod_name[MAX_PATH] = L"unknown";
  if (rec && GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                    GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                                reinterpret_cast<LPCWSTR>(rec->ExceptionAddress), &mod)) {
    GetModuleFileNameW(mod, mod_name, MAX_PATH);
    // Offset into the module for symbol lookup later.
    uintptr_t base = reinterpret_cast<uintptr_t>(mod);
    wchar_t offset[32];
    swprintf_s(offset, 32, L"+0x%llx",
               reinterpret_cast<uintptr_t>(rec->ExceptionAddress) - base);
    wcscat_s(mod_name, MAX_PATH, offset);
  }

  FILE* f = nullptr;
  if (_wfopen_s(&f, path, L"w") == 0 && f) {
    SYSTEMTIME st;
    GetLocalTime(&st);
    fwprintf(f, L"crash at %04u-%02u-%02u %02u:%02u:%02u\n", st.wYear, st.wMonth,
             st.wDay, st.wHour, st.wMinute, st.wSecond);
    fwprintf(f, L"exception code: 0x%08X\n", rec ? rec->ExceptionCode : 0);
    fwprintf(f, L"address: %p\n", rec ? rec->ExceptionAddress : nullptr);
    fwprintf(f, L"module: %s\n", mod_name);
    fwprintf(f, L"dump: %s\n", dump_path);
    fclose(f);
  }
}

LONG WINAPI OnCrash(EXCEPTION_POINTERS* info) {
  static bool entered = false;
  if (entered) {
    return EXCEPTION_CONTINUE_SEARCH;
  }
  entered = true;

  if (g_dump_dir[0] == L'\0') {
    BuildDumpDir();
  }
  if (g_dump_dir[0] == L'\0') {
    return EXCEPTION_CONTINUE_SEARCH;
  }

  SYSTEMTIME st;
  GetLocalTime(&st);
  wchar_t dump_path[MAX_PATH];
  swprintf_s(dump_path, MAX_PATH, L"%s\\crash-%04u%02u%02u-%02u%02u%02u.dmp",
             g_dump_dir, st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute,
             st.wSecond);

  HANDLE file = CreateFileW(dump_path, GENERIC_WRITE, 0, nullptr,
                            CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file != INVALID_HANDLE_VALUE) {
    MINIDUMP_EXCEPTION_INFORMATION mei;
    mei.ThreadId = GetCurrentThreadId();
    mei.ExceptionPointers = info;
    mei.ClientPointers = FALSE;
    HANDLE process = GetCurrentProcess();
    DWORD pid = GetCurrentProcessId();
    (void)pid;
    MiniDumpWriteDump(process, pid, file, MiniDumpNormal, &mei, nullptr,
                      nullptr);
    CloseHandle(file);
  }

  WriteSummary(info, dump_path);
  return EXCEPTION_CONTINUE_SEARCH;
}

}  // namespace

void InstallCrashHandler() {
  BuildDumpDir();
  SetUnhandledExceptionFilter(OnCrash);
}

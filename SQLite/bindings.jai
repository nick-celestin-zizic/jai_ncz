#if OS == .WINDOWS && CPU == .X64 {
    sqlite3_lib :: #library,no_static_library "windows/bin/x64/sqlite3";
    #load "windows/windows.jai";
} else
#if OS == .ANDROID && CPU == .ARM64 {
    sqlite3_lib :: #library,no_static_library "android/bin/arm64/sqlite3";
    #load "android/android.jai";
} else
#assert false "This OS/CPU combination is not supported!";
#assert OS == .WINDOWS;

// Based on: https://github.com/cmuratori/dtc
/*
MIT License

Copyright (c) 2021 Casey Muratori

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/

Input_State :: struct {
    shift_state := false;
    ctrl_state  := false;
    alt_state   := false;
    
    mouse_delta_x := 0;
    mouse_delta_y := 0;
    mouse_delta_z := 0;
    
    events_this_frame:   [..] Input.Event;
    window_resizes: [..] Input.Window_Resize_Record;
    
    input_button_states: [Input.NUM_BUTTON_STATES] Input.Key_Current_State;
    input_application_has_focus := false;
}

create_dangerous_window :: (width: int, height: int, title: string) -> WT.Window_Type {
    using Windows;
    
    one_time_init(*initialized, #code {
        SetProcessDPIAware();        
        timeBeginPeriod(1); // Windows is very bad at thread-switching by default unless you do this. Sad.
        
        main_thread_id = GetCurrentThreadId();
        
        wait_handle: HANDLE = CreateEventW(null, 0, 0, null);
        Basic.assert(wait_handle != null);
        
        pump_thread = CreateThread(null, 0, xx pump_thread_proc, *wait_handle, 0, null);
        Basic.assert(xx pump_thread);
        
        result := WaitForSingleObject(wait_handle, INFINITE);
        Basic.assert(result == WAIT_OBJECT_0);
        CloseHandle(wait_handle);
        
        // copypasta from Window_Creation for now...
        hInstance = GetModuleHandleW(null);

        // Load the first icon resource (RESOURCE_ID_FIRST_ICON).
        icon := LoadIconW(hInstance, xx(2));
        err := GetLastError();
    
        // If the icon is null, then use the first one found in the exe.
        if icon == null {
            exe_path : [MAX_PATH]u16;
            GetModuleFileNameW(null, exe_path.data, MAX_PATH);
    
            icon = ExtractIconW(hInstance, exe_path.data, 0); // 0 means first icon.
        }
        
        WindowClass: Windows.WNDCLASSEXW;
        WindowClass.cbSize = size_of(WNDCLASSEXW);
        WindowClass.style                = CS_OWNDC;
        WindowClass.cbClsExtra           = 0;
        WindowClass.cbWndExtra           = 0;
        WindowClass.hInstance            = hInstance;
        WindowClass.hIcon                = icon;
        WindowClass.hCursor              = LoadCursorW(null, IDC_ARROW);
        WindowClass.lpszMenuName         = null;
        WindowClass.lpszClassName        = Windows_Utf8.utf8_to_wide(WINDOW_CLASS_NAME,, Basic.temp);
    
        WindowClass.lpfnWndProc = input_window_proc;
    
    
        // Register the window class.
        hr := RegisterClassExW(*WindowClass);
        Basic.assert(xx hr);
        
        
        // putting the Input initialization here because why not...
        Input.init_key_code_tables();
        Input.init_input_system();
        InitializeCriticalSection(*csection);
    });
    
    Basic.push_allocator(windows_global_allocator_proc, null);
    
    Baby := Basic.New(the_baby);
    Baby.dwExStyle = 0;
    Baby.lpClassName  = Windows_Utf8.utf8_to_wide(WINDOW_CLASS_NAME);
    Baby.lpWindowName = Windows_Utf8.utf8_to_wide(title);
    Baby.dwStyle = WS_OVERLAPPEDWINDOW|WS_VISIBLE;
    Baby.X = CW_USEDEFAULT;
    Baby.Y = CW_USEDEFAULT;
    Baby.nWidth = xx width;
    Baby.nHeight = xx height;
    Baby.hInstance = hInstance;
    the_hwnd = SendMessageW(ServiceWindow, CREATE_DANGEROUS_WINDOW, xx Baby, 0).(HWND);
    
    // Display the window
    UpdateWindow(the_hwnd);
    ShowWindow(the_hwnd, SW_SHOW);
    
    return the_hwnd;
}

the_hwnd: Windows.HANDLE;

// most of this is copypasta from Input/windows.jai:update_window_events, but without the Translate and Dispacth stuff
update_dangerous_window_events :: () -> *Input_State {
    using Windows;
    
    // TODO: copy over the stuff
    
    
    EnterCriticalSection(*csection);
    defer LeaveCriticalSection(*csection);
    
    FP.reset(*input_state_pool);
    copied_input_state = DC.Deep_Copy(*input_state, {},, Allocator.{FP.flat_pool_allocator_proc, *input_state_pool});
    
    input_per_frame_event_and_flag_update(*input_state);
    
    using *input_state;
    // @Robustness: Maybe do this for all keystrokes that are down? Sigh...
    if alt_state || (input_button_states[Input.Key_Code.ALT] & .DOWN) { // Checking both just to be paranoid about desync between them.
        state := GetAsyncKeyState(VK_MENU);  // GetAsyncKeyState actually checks the key, not to be confused with GetKeyState, which does nothing.
        if !(state & 0x8000) {
            alt_state = false;
            input_button_states[Input.Key_Code.ALT] |= .END;
        }
    }

    if ctrl_state || (input_button_states[Input.Key_Code.CTRL] & .DOWN) { // Checking both just to be paranoid about desync between them.
        state := GetAsyncKeyState(VK_CONTROL);  // GetAsyncKeyState actually checks the key, not to be confused with GetKeyState, which does nothing.
        if !(state & 0x8000) {
            ctrl_state = false;
            input_button_states[Input.Key_Code.CTRL] |= .END;
        }
    }

    if shift_state || (input_button_states[Input.Key_Code.SHIFT] & .DOWN) { // Checking both just to be paranoid about desync between them.
        state := GetAsyncKeyState(VK_SHIFT);  // GetAsyncKeyState actually checks the key, not to be confused with GetKeyState, which does nothing.
        if !(state & 0x8000) {
            shift_state = false;
            input_button_states[Input.Key_Code.SHIFT] |= .END;
        }
    }
    
    return copied_input_state;
}

get_window_resizes :: () -> []Input.Window_Resize_Record {
    Basic.assert(xx copied_input_state);
    return copied_input_state.window_resizes;
}

#scope_module
Basic :: #import "Basic"; // for assert
Input :: #import "Input";
FP    :: #import "Flat_Pool";
DC    :: #import "Deep_Copy";
Windows      :: #import "Windows";
Windows_Utf8 :: #import "Windows_Utf8";

initialized: s32 = 0;

WM_USER :: 0x0400;
CREATE_DANGEROUS_WINDOW  :: WM_USER + 0x1337;
DESTROY_DANGEROUS_WINDOW :: WM_USER + 0x1338;

main_thread_id: Windows.DWORD;

hInstance: *void;
csection: Windows.CRITICAL_SECTION; // used when copying input_state
input_state: Input_State; // the state that gets modified in the input_window_proc
copied_input_state: *Input_State;
input_state_pool: FP.Flat_Pool; // memory that we use to when we copy the state to return to the user

windows_global_allocator_proc :: (mode: Allocator_Mode, requested_size: s64, _: s64, _: *void, _: *void) -> *void {
    Basic.assert(mode == .ALLOCATE);
    return Windows.GlobalAlloc(0, xx requested_size);
}

// we return []u8 since we cannot return bare pointers from compile-time execution
// and utf8_to_wide returns the number of bytes. Be careful!
L :: (s: string, loc := #caller_location) -> []u8 #compile_time {
    C :: #import "Compiler";
    data, ok, count := Windows_Utf8.utf8_to_wide(s);
    if !ok C.compiler_report("Could not widen string!", loc=loc);
    return { count, xx data };
}

DTC_CLASS   :: #run L("DTCClass");
DTC_SERVICE :: #run L("DTCService");
WINDOW_CLASS_NAME :: "Default Window Class";

the_baby :: struct {
    dwExStyle:    Windows.DWORD;
    lpClassName:  Windows.LPCWSTR;
    lpWindowName: Windows.LPCWSTR;
    dwStyle:      Windows.DWORD;
    X:            s32;
    Y:            s32;
    nWidth:       s32;
    nHeight:      s32;
    hWndParent:   Windows.HWND;
    hMenu:        Windows.HMENU;
    hInstance:    Windows.HINSTANCE;
    lpParam:      *void;
}

kernel32 :: #library,system "kernel32";
SetEvent :: (hEvent: Windows.HANDLE) -> Windows.BOOL #foreign kernel32;
GlobalFree :: (hMem: Windows.HGLOBAL) -> Windows.HGLOBAL #foreign kernel32;

user32 :: #library,system "user32";
GetMessageW :: (lpMsg: *Windows.MSG, hWnd: Windows.HWND, wMsgFilterMin: u32, wMsgFilterMax: u32) -> Windows.BOOL #foreign user32;
PostThreadMessageW :: (idThread: Windows.DWORD, Msg: u32, wParam: Windows.WPARAM, lParam: Windows.LPARAM) -> Windows.BOOL #foreign user32;
SendMessageW :: (hWnd: Windows.HWND, Msg: u32, wParam: Windows.WPARAM, lParam: Windows.LPARAM) -> Windows.LRESULT #foreign user32;
InvalidateRect :: (hWnd: Windows.HWND, rect: *Windows.RECT, erase: bool) -> bool #foreign user32;


pump_thread: Windows.HANDLE;
pump_thread_proc :: (lpParam: *void) -> Windows.DWORD #c_call {
    /* NOTE(casey): At startup, you create one hidden window used to handle requests
       to create or destroy windows.  There's nothing special about this window; it
       only exists because Windows doesn't have a way to do a remote thread call without
       a window handler.  You could instead just do this with your own synchronization
       primitives if you wanted - this is just the easiest way to do it on Windows
       because they've already built it for you.
    */
    
    using Windows;
    wait_handle := lpParam.(*HANDLE).*;
    
    ServiceWindowClass.cbSize = size_of(type_of(ServiceWindowClass));
    ServiceWindowClass.lpfnWndProc = service_window_proc;
    ServiceWindowClass.hInstance = GetModuleHandleW(null);
    // ServiceWindowClass.hIcon = LoadIconA(null, IDI_APPLICATION);
    ServiceWindowClass.hCursor = LoadCursorA(null, IDC_ARROW);
    ServiceWindowClass.hbrBackground = xx GetStockObject(BLACK_BRUSH);
    ServiceWindowClass.lpszClassName = xx DTC_CLASS.data;
    RegisterClassExW(*ServiceWindowClass);

    ServiceWindow = CreateWindowExW(
        0, ServiceWindowClass.lpszClassName, xx DTC_SERVICE.data, 0,
        CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT,
        null, null, ServiceWindowClass.hInstance, null
    );
    
    // NOTE(casey): Once the service window is created, you can start the main thread,
    // which is where all your app code would actually happen.
    SetEvent(wait_handle);
    
    // NOTE(casey): This thread can just idle for the rest of the run, forwarding
    // messages to the main thread that it thinks the main thread wants.
    while true {
        Message: MSG;
        GetMessageW(*Message, null, 0, 0);
        TranslateMessage(*Message);
        if (Message.message == WM_CHAR)
        || (Message.message == WM_KEYDOWN)
        || (Message.message == WM_QUIT)
        || (Message.message == WM_SIZE)
        then PostThreadMessageW(main_thread_id, Message.message, Message.wParam, Message.lParam);
        else DispatchMessageW(*Message);
    }
    
    return 0;
}

ServiceWindowClass: Windows.WNDCLASSEXW;
ServiceWindow: Windows.HWND;
service_window_proc :: (Window: Windows.HWND, Message: u32, WParam: Windows.WPARAM, LParam: Windows.LPARAM) -> Windows.LRESULT #c_call {
    /* NOTE(casey): This is not really a window handler per se, it's actually just
       a remote thread call handler. Windows only really has blocking remote thread
       calls if you register a WndProc for them, so that's what we do.

       This handles CREATE_DANGEROUS_WINDOW and DESTROY_DANGEROUS_WINDOW, which are
       just calls that do CreateWindow and DestroyWindow here on this thread when
       some other thread wants that to happen.
    */
    using Windows;
    
    Result: LRESULT = 0;

    if Message == {
    case CREATE_DANGEROUS_WINDOW; {
        Baby := WParam.(*the_baby);
        Result = xx CreateWindowExW(
            Baby.dwExStyle,
            Baby.lpClassName,
            Baby.lpWindowName,
            Baby.dwStyle,
            Baby.X,
            Baby.Y,
            Baby.nWidth,
            Baby.nHeight,
            Baby.hWndParent,
            Baby.hMenu,
            Baby.hInstance,
            Baby.lpParam
        );
        
        GlobalFree(Baby.lpWindowName);
        GlobalFree(Baby.lpClassName);
        GlobalFree(Baby);
    }
    case DESTROY_DANGEROUS_WINDOW; DestroyWindow(xx WParam);
    case; Result = DefWindowProcW(Window, Message, WParam, LParam);
    }

    return Result;
}

input_per_frame_event_and_flag_update :: (using state: *Input_State) {
    // Called once per frame, probably.

    for events_this_frame {
        allocator := it.files.allocator;  // Same allocator for filenames and the array itself.

        for file: it.files {
            Basic.free(file,, allocator);
        }

        Basic.array_free(it.files,, allocator);
    }

    Basic.array_reset(*events_this_frame);

    mask     := ~Input.Key_Current_State.START;
    end_mask := ~(Input.Key_Current_State.END | .DOWN | .START);
    // @Speed: Could just keep a list of who is not currently set.
    for * input_button_states {
        if it.* & .END {
            it.* &= end_mask;
        } else {
            it.* &= mask;
        }
    }

    mouse_delta_x = 0;
    mouse_delta_y = 0;
    mouse_delta_z = 0;
}

// copied from modules/Input
input_window_proc :: (hwnd: Windows.HWND, message: u32, wParam: Windows.WPARAM, lParam: Windows.LPARAM) -> s64 #c_call {
    using Windows;
    
    EnterCriticalSection(*csection);
    defer LeaveCriticalSection(*csection);
    
    ctx: #Context;
    push_context ctx {
        using Input.Key_Code;

        if message == {
          case WM_SYSCOMMAND;
            return DefWindowProcW(hwnd, message, wParam, lParam);

          case WM_ACTIVATEAPP;
            if wParam {  // We are being activated.

                    // We do our best to provide the application with reliable key states without brute force sampling every key.
                    // The intended rules are that a key down event will be sent when a key is depressed and will be followed
                    // by zero or more key down events with the repeat flag set as long as the key remains down.  A key up event
                    // will be sent when the key is released.
                    // In practice:
                    // 1. An application will always be notified when it has or gains focus if a key is up.
                // 2. An application will always be notified when it has focus if a key is down.
                // 3. An application will *usually* be notified when it gains focus if a key is down.
                // So the one thing you can't rely on is being notified if a key is pressed while the application is out of
                // focus and then the application gains focus.  In the rare cases where that doesn't happen, the key will
                // have to be released and re-pressed for the application to get a key down event.
                for key_down, vkey: key_down_table {
                    state := GetAsyncKeyState(cast,trunc(s32) vkey);
                    if !(state & 0x8000) {
                        send_key_event(get_key_code(vkey), false);
                        remove;
                    }
                }
            }
            
	        return DefWindowProcW(hwnd, message, wParam, lParam);

          case WM_SYSKEYDOWN; #through;
          case WM_KEYDOWN;

            repeat := ((cast (s32) lParam) & 0x40000000) != 0;
            maybe_send_vkey_event(wParam, true, repeat);

          case WM_SYSKEYUP; #through;
          case WM_KEYUP;

            maybe_send_vkey_event(wParam, false);

          case WM_SYSCHAR;
              // This is here to prevent beeps when a Alt key combo is pressed. If we don't return 0, windows helpfully emits a beep sound to
              // indicate the user that the key wasn't handled.

          case WM_CHAR;
            keycode := wParam;

            if keycode > 31 {
                // Control characters generate key codes < 32, but these are redundant
                // with KEYDOWN events and are also ambiguous (ctrl-m generates 13, but
                // so does RETURN.)
                event: Event;
                event.type = .TEXT_INPUT;
                event.utf32 = xx keycode;

                array_add(*events_this_frame, event);
            }

          case WM_SETFOCUS;
            input_application_has_focus = true;
          case WM_KILLFOCUS;
            input_application_has_focus = false;
          case WM_PAINT;
		    ValidateRect(hwnd, null);
	        return DefWindowProcW(hwnd, message, wParam, lParam);

          case WM_LBUTTONDOWN; #through;
          case WM_LBUTTONUP;
            maybe_send_vkey_event(VK_LBUTTON, message == WM_LBUTTONDOWN);

            if message == WM_LBUTTONDOWN SetCapture(hwnd);
            else ReleaseCapture();

          case WM_RBUTTONDOWN; #through;
          case WM_RBUTTONUP;
            maybe_send_vkey_event(VK_RBUTTON, message == WM_RBUTTONDOWN);

         case WM_MBUTTONDOWN; #through;
         case WM_MBUTTONUP;
            maybe_send_vkey_event(VK_MBUTTON, message == WM_MBUTTONDOWN);

          case WM_MOUSEMOVE;
            // We don't have mouse move events yet, but we'll record the delta.


            // We use Raw Input for mouse position stuff now.
/*
            x := (lParam & 0xffff);
            y := (lParam >> 16) & 0xffff;
            mouse_delta_x += x - last_mouse_event_x;
            mouse_delta_y += y - last_mouse_event_y;

            last_mouse_event_x = x;
            last_mouse_event_y = y;
*/
          case WM_MOUSEWHEEL;
            event: Event;
            event.type = .MOUSE_WHEEL;
            event.typical_wheel_delta = WHEEL_DELTA;
            event.wheel_delta = xx cast,trunc(s16)(wParam >> 16);
            array_add(*events_this_frame, event);

            mouse_delta_z += event.wheel_delta;

          case WM_XBUTTONUP; #through;
          case WM_XBUTTONDOWN;
            // Handle mouse "thumb" buttons. 
            //
            // NOTE(Charles): These buttons are typically used for a programs "forward" and "backward" operations. There is also
            // the WM_APPCOMMAND message that will give us APPCOMMAND_BROWSER_BACKWARD/FORWARD, maybe they are better to use?

            // low/high word of lParam contains the x/y coord of mouse.
            XBUTTON1 :: 0x0001;
            XBUTTON2 :: 0x0002;

            // hi has what button was pressed.
            // lo has flags for whether control, shift, or other mouse buttons are prssed (MK_*), but we already handle modifier keys.
            double_world := cast,no_check(u32, wParam);
            hi := (double_world >> 16) & 0xffff;
            lo := (double_world >>  0) & 0xffff;

            key_down := message == WM_XBUTTONDOWN;
            if hi == XBUTTON1 {
                send_key_event(.MOUSE_BUTTON_EXTRA_1, key_down);
            } else {
                assert(hi == XBUTTON2, "Unexpected hi word during WM_XBUTTONDOWN message. Expected XBUTTON1/2 but got %. wParam was %", hi, wParam);

                send_key_event(.MOUSE_BUTTON_EXTRA_2, key_down);
            }

            return 1;

          case WM_CLOSE; #through;
          case WM_QUIT;
            event: Event;
            event.type = .QUIT;
            array_add(*events_this_frame, event);
	        return DefWindowProcW(hwnd, message, wParam, lParam);

          case WM_INPUT;
            extra := GetMessageExtraInfo();

            if (extra & 0x82) == 0x82 {
                // @Hack: Ignore touch input! There is no documentation of this
                // that I can see. This is just what I needed to do to filter
                // out fake mouse input generated by WM_TOUCH. I would regard
                // this as extremely fragile and could-break-at-any-time.
            } else {
                process_raw_input(cast(HRAWINPUT)lParam);
            }

            DefWindowProcW(hwnd, message, wParam, lParam);  // This is required for some reason.    // @@ Why?
          case WM_SIZE;
            if wParam == {
              case SIZE_MAXIMIZED;
                window_minimized = false;
                add_resize_record(hwnd);
              case SIZE_RESTORED;
                  if window_minimized window_minimized = false;
                  else add_resize_record(hwnd);
              case SIZE_MINIMIZED;
                  window_minimized = true;
            }
            return 0;
          case WM_MOVE;
            add_move_record(hwnd);
            return 0;
          case WM_EXITSIZEMOVE;
            add_resize_record(hwnd);
            return 0;
          case WM_DPICHANGED;
            y_dpi := (wParam >> 16) & 0xFFFF;
            x_dpi := (wParam)       & 0xFFFF;

            rect := cast(*RECT) lParam;

            w := rect.right - rect.left;
            h := rect.bottom - rect.top;

            SetWindowPos(hwnd, HWND_TOPMOST, rect.left, rect.top, w, h, SWP_NOACTIVATE|SWP_NOZORDER);
            return 0;
          case WM_DROPFILES;
 	  	    drop := cast(HDROP) wParam;
 	 	    // If "0xFFFFFFFF" as the second parameter: return the count of files dropped.
 	 	    file_paths_count := DragQueryFileW(drop, 0xFFFFFFFF, null, 0);
            assert(file_paths_count > 0);

            allocator := context.input_handler.window_proc_allocator;
            if !allocator.proc  allocator = context.default_allocator;
            
            files: [..] string;
            files.allocator = allocator;
            array_reserve(*files, file_paths_count);

 	 	    for i: 0..file_paths_count-1 {
 	 	        // If null as the third parameter: return the length of the path, not counting the trailing '\0'.
 	 	        file_name_wide_count := DragQueryFileW(drop, i, null, 0) + 2;
 	 	        assert(file_name_wide_count > 0);

                file_name_wide := cast(*u16) alloc(file_name_wide_count * size_of(u16),, temp);
 	 	        ok := DragQueryFileW(drop, i, file_name_wide, file_name_wide_count);
 	 	        assert(ok > 0); // means success

 	  	        file_name := wide_to_utf8(file_name_wide,, allocator);
 	 	        array_add(*files, file_name);
 	 	    }

 	 	    DragFinish(drop);

 	  	    event: Event;
 	 	    event.type  = .DRAG_AND_DROP_FILES;
            event.files = files;
 	 	    array_add(*events_this_frame, event);
            return 0;

          case WM_SETCURSOR;
            if windows_ignore_setcursor_messages return 0;
	        else return DefWindowProcW(hwnd, message, wParam, lParam);

          // WM_TOUCH is currently used for touch input. There is a newer POINTER api, eg WM_POINTERDOWN that combines
          // pen, touch, mouse together that might be worth considering in the future.
          case WM_TOUCH;
            // There doesn't appear to be a way to know what the max number of points we might get is.
            touch_points_count := wParam & 0xFFFF;
            touch_points := NewArray(xx touch_points_count, TOUCHINPUT,, temp);

            touch_input_handle := cast(HTOUCHINPUT) lParam;

            if GetTouchInputInfo(touch_input_handle, xx touch_points.count, touch_points.data, size_of(TOUCHINPUT)) {
                defer CloseTouchInputHandle(touch_input_handle);

                for touch_points {
                    // TOUCHINPUT.x/y are in hundredths of a pixel
                    x := TOUCH_COORD_TO_PIXEL(it.x);
                    y := TOUCH_COORD_TO_PIXEL(it.y);

                    // Just create events for the "primary" touch for now. Primary is the first to touch, not necessarily
                    // the last
                    if it.dwFlags & TOUCHEVENTF_PRIMARY {
                        if it.dwFlags & TOUCHEVENTF_DOWN {
                            touch_event: Event;
                            touch_event.type = .TOUCH;
                            touch_event.touch_index = 0;
                            touch_event.touch_type = .PRESSED;
                            array_add(*events_this_frame, touch_event);
                        } else if it.dwFlags & TOUCHEVENTF_UP {
                            touch_event: Event;
                            touch_event.type = .TOUCH;
                            touch_event.touch_index = 0;
                            touch_event.touch_type = .RELEASED;
                            array_add(*events_this_frame, touch_event);
                        }
                    }
                }

                return 0;

            } else {
                System :: #import "System";
                code, s := System.get_error_value_and_string();
                log_error("GetTouchInputInfo() failed with error %: %", code, s);
            }

            return DefWindowProcW(hwnd, message, wParam, lParam);

          case WM_CREATE;
            // Look for already-existing xbox controllers
            dev := SetupDiGetClassDevsW(*XBOX_GUID, null, null, DIGCF_DEVICEINTERFACE | DIGCF_PRESENT);
            if dev == INVALID_HANDLE_VALUE return DefWindowProcW(hwnd, message, wParam, lParam);
            idata: SP_DEVICE_INTERFACE_DATA;
            idata.cbSize = size_of(SP_DEVICE_INTERFACE_DATA);

            index: u32 = 0;
            while SetupDiEnumDeviceInterfaces(dev, null, *XBOX_GUID, index, *idata) {
                size: u32;
                SetupDiGetDeviceInterfaceDetailW(dev, *idata, null, 0, *size, null);
                detail := cast(*SP_DEVICE_INTERFACE_DETAIL_DATA_W)alloc(size,, temp);
                detail.cbSize = size_of(SP_DEVICE_INTERFACE_DETAIL_DATA_W); // yes, sizeof of structure, not allocated memory

                data: SP_DEVINFO_DATA;
                data.cbSize = size_of(SP_DEVINFO_DATA);

                if SetupDiGetDeviceInterfaceDetailW(dev, *idata, detail, size, *size, *data) {
                    xbox_connect(detail.DevicePath.data);
                }
                index += 1;
            }

            SetupDiDestroyDeviceInfoList(dev);


        
          case WM_DEVICECHANGE;
            hdr := cast(*DEV_BROADCAST_HDR)lParam;
            if !hdr || hdr.dbch_devicetype != DBT_DEVTYP_DEVICEINTERFACE return DefWindowProcW(hwnd, message, wParam, lParam);
            dif := cast(*DEV_BROADCAST_DEVICEINTERFACE_W)hdr;
            if wParam == {
                case DBT_DEVICEARRIVAL;
                    xbox_connect(dif.dbcc_name.data);
                case DBT_DEVICEREMOVECOMPLETE;
                    xbox_disconnect(dif.dbcc_name.data);
                case;
                    return DefWindowProcW(hwnd, message, wParam, lParam);
            }

          case;
	        return DefWindowProcW(hwnd, message, wParam, lParam);
	    }

        return 0;
    }
}



init_input_system :: () {
    rid := RAWINPUTDEVICE.[
        .{ usUsagePage = HID_USAGE_PAGE_GENERIC,
           usUsage     = HID_USAGE_GENERIC_MOUSE
         },

        // IC: We are not using the RIDEV_NOHOTKEYS flag anymore, because it interferes with the Alt-Tab dialog.
        // This means that we are not blocking the windows logo key and that pressing it will cause the app to lose the focus.
        .{ usUsagePage = HID_USAGE_PAGE_GENERIC,
           usUsage     = HID_USAGE_GENERIC_KEYBOARD
         },
        .{ usUsagePage = HID_USAGE_PAGE_GENERIC,
           usUsage     = HID_USAGE_GENERIC_JOYSTICK
         },
        .{ usUsagePage = HID_USAGE_PAGE_GENERIC,
           usUsage     = HID_USAGE_GENERIC_GAMEPAD
         }
    ];
    
    if RegisterRawInputDevices(rid.data, rid.count, size_of(RAWINPUTDEVICE)) == 1 {
        // Do nothing.
    } else {
        log_error("Failed to initialize Raw Input.\n");
        assert(false);
    }

    // @@ Enable/Disable shortcut keys?

    // Disable StickyKeys/etc shortcuts but if the accessibility feature is on,
    // then leave the settings alone as its probably being usefully used

    sk: STICKYKEYS;
    SystemParametersInfoW(SPI_GETSTICKYKEYS, size_of(STICKYKEYS), *sk, 0);

    tk: TOGGLEKEYS;
    SystemParametersInfoW(SPI_GETTOGGLEKEYS, size_of(TOGGLEKEYS), *tk, 0);

    fk: FILTERKEYS;
    SystemParametersInfoW(SPI_GETFILTERKEYS, size_of(FILTERKEYS), *fk, 0);

    // Disable shortcuts:
    {
        skOff := sk;
        if (skOff.dwFlags & SKF_STICKYKEYSON) == 0 {
            // Disable the hotkey and the confirmation
            skOff.dwFlags &= ~SKF_HOTKEYACTIVE;
            skOff.dwFlags &= ~SKF_CONFIRMHOTKEY;
            skOff.dwFlags &= ~SKF_HOTKEYSOUND;

            result := SystemParametersInfoW(SPI_SETSTICKYKEYS, size_of(STICKYKEYS), *skOff, 0);
            k := result;
        }

        tkOff := tk;
        if (tkOff.dwFlags & TKF_TOGGLEKEYSON) == 0 {
            // Disable the hotkey and the confirmation
            tkOff.dwFlags &= ~TKF_HOTKEYACTIVE;
            tkOff.dwFlags &= ~TKF_CONFIRMHOTKEY;
            tkOff.dwFlags &= ~TKF_HOTKEYSOUND;

            result := SystemParametersInfoW(SPI_SETTOGGLEKEYS, size_of(TOGGLEKEYS), *tkOff, 0);
            k := result;
        }

        fkOff := fk;
        if (fkOff.dwFlags & FKF_FILTERKEYSON) == 0 {
            // Disable the hotkey and the confirmation
            fkOff.dwFlags &= ~FKF_HOTKEYACTIVE;
            fkOff.dwFlags &= ~FKF_CONFIRMHOTKEY;
            fkOff.dwFlags &= ~FKF_HOTKEYSOUND;

            result := SystemParametersInfoW(SPI_SETFILTERKEYS, size_of(FILTERKEYS), *fkOff, 0);
            k := result;
        }
    }
}


#scope_file
WT :: #import "Window_Type";
// WC :: #import "Window_Creation";
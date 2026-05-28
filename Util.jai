silent_logger :: (message: string, data: *void, info: Log_Info) { }

shift :: inline (arr: *[]$T) -> T #no_abc { // we do the bounds check explicitly with assert
    Basic.assert(xx arr.count, "Cannot shift an empty array");
    result    := arr.*[0];
    arr.count -= 1;
    arr.data  += 1;
    return result;
}

// these memoize procs are an experiment in doing the python style decorator thing by using #bake_arguments
// idk it might not be worth the added complexity and #run overhead for the global version....

memoize_global :: (_key: K, $cache: Code, $proc: (k: *$K) -> $V) -> V {
    #run {
        result, type := Compiler.get_root_type(cache);
        info := (*type).(**Type_Info_Struct).*;
        if result != .SUCCESS Compiler.compiler_report(Basic.tprint(
            "Global cache expression could not be typed, got result %", result
        ), loc = Compiler.make_location(Compiler.compiler_get_nodes(cache)));
        if info.type != .STRUCT
        || info.polymorph_source_struct != type_info(HT.Table(int, int)).polymorph_source_struct
        || info.specified_parameters.count < 2
        || K != (*info.constant_storage[info.specified_parameters[0].offset_into_constant_storage]).(*Type).*
        || V != (*info.constant_storage[info.specified_parameters[1].offset_into_constant_storage]).(*Type).*
        Compiler.compiler_report(Basic.tprint(
            "Type of cache expression must be Table(%, %), but got %", K, V, type
        ), loc = Compiler.make_location(Compiler.compiler_get_nodes(cache)));
    }
    key := _key;
    cache_pointer := *(#insert cache);
    found, value  := HT.table_find(cache_pointer, key);
    if found return value;
    value = inline proc(*key);
    HT.table_add(cache_pointer, key, value);
    return value;
}

memoize_userdata :: (userdata: *$T, key: K, $proc: (c: type_of(userdata), k: $K) -> ($V)) -> V {
    table := *userdata.cache;
    found, value := Hash_Table.table_find(table, key);
    if found return value;
    value = inline proc(userdata, key);
    Hash_Table.table_add(table, key, value);
    return value;
}
    
// These are useful if you just want to pass a simple struct as a key to a Hash_Table.Table
hash_bytes :: inline (x) => Hash.get_hash(string.{size_of(type_of(x)), xx *x});
comp_bytes :: inline (a, b) => memcmp(*a, *b, size_of(type_of(a))) == 0;
copy_bytes :: inline (dst: *$T, src: *T) { memcpy(dst, src, size_of(T)); }
zero_bytes :: inline (p: *$T) { memset(p, 0, size_of(T)); }
init_bytes :: Basic.Initialize;

// Really nice to have....
push_state :: (var: Code, val := #code,null) #expand {
    old := (#insert var);
    #if val then (#insert var) = (#insert val);
    `defer (#insert var) = old;
}

// Kinda dumb tbh, but sometimes you really can gurantee that the builder will fit in the base buffer
builder_to_string_no_copy :: (sb: *Basic.String_Builder) -> string {
    base  := Basic.get_base_buffer(sb);
    count := Basic.builder_string_length(sb);
    Basic.assert(count == base.count);
    return .{count, Basic.get_buffer_data(base)};
}

/*
    Printers!
    I normally call set_printer(Math.math_struct_printer, etc) on startup to get a nice struct printer that prints stuff in the long form
    while also dereferencing pointers. I also include a couple of extra printers that you can plug in for doing silly stuff like printing
    hash table contents and memory sizes.
*/

// you have to do #bake_arguments deref_struct_printer(extra_printers=.[...], options=.{...}); to get a valid struct printer
Printer :: #type (sb: *Basic.String_Builder, _item: Any, _user_data: *void) -> bool;

// Set the printer defaults that I like and be able to add application specific printers
set_printer :: inline ($printers: ..Printer, $options := Deref_Struct_Printer_Options.{}) {
    using context.print_style;
    default_format_struct.use_long_form_if_more_than_this_many_members = -1;
    default_format_struct.use_newlines_if_long_form = true;
    struct_printer = #bake_arguments deref_struct_printer(extra_printers = printers, options = options);
}

// this is basically just sprint("%", value), but you can provide a custom printer. Might as well use the Printer type since I already defined it!
to_string :: (a: Any, printer: Printer = null) -> string {
    sb: Basic.String_Builder;
    if printer {
        printed := printer(*sb, a, context.print_style.struct_printer_data);
        Basic.assert(printed);
    } else {
        Basic.print_item_to_builder(*sb, a);
    }
    return Basic.builder_to_string(*sb);
}

// Why not just have these a part of the user data? Idk just personal preference ig.... This might be a temperance violation tho...
Deref_Struct_Printer_Options :: struct {
    markup_derefs := true; // adds a "*" before and a "(address)" after every dereferenced item printed
}

deref_struct_printer :: (sb: *Basic.String_Builder, _item: Any, _user_data: *void, $extra_printers: []Printer, $options: Deref_Struct_Printer_Options) -> bool {
    if !_item.value_pointer return false;
    using Basic;
    
    // User data is null by default and we set it at the top level of printing a struct
    // to a list of pointers we have derefed in order to prevent cycles. If a cycle was
    // detected we just print the address. This is a little wasteful, but I prefer it over
    // needing to pass one in at startup and having it use a more complex allocator
    PT :: [..]*void;
    pointer_table := _user_data.(*PT);
    if !_user_data {
        pointer_table = New(PT,,  temp);
        pointer_table.allocator = temp;
        context.print_style.struct_printer_data = pointer_table;
    }
    defer if !_user_data context.print_style.struct_printer_data = null;
    
    derefed := false;
    item := _item;
    if item.type.type == .POINTER {
        derefed = true;
        
        item.value_pointer = (cast(**void)_item.value_pointer).*;
        if !item.value_pointer return false;
        if array_find(pointer_table.*, item.value_pointer) return false; // cycle detected!
        
        item.type = (cast(*Type_Info_Pointer)_item.type).pointer_to;
        
        if options.markup_derefs append(sb, "*");
        array_add(pointer_table, item.value_pointer);
    }
    
    defer if derefed {
        if options.markup_derefs print(sb, "(%)", item.value_pointer);
        array_unordered_remove_by_value(pointer_table, item.value_pointer);
    }
    
    for printer: extra_printers if printer(sb, item, pointer_table) return true;
    
    if derefed {
        print_item_to_builder(sb, item);
        return true;
    }
    
    return false;
}

source_code_location_printer :: (sb: *Basic.String_Builder, item: Any, user_data: *void = null) -> bool {
    if item.type != type_info(Source_Code_Location) return false;
    loc := item.value_pointer.(*Source_Code_Location).*;
    Basic.print(*sb, "%:%,%:", loc.fully_pathed_filename, loc.line_number, loc.character_number);
    return true;
}

code_node_printer :: (sb: *Basic.String_Builder, item: Any, user_data: *void = null) -> bool #compile_time {
    if item.type != type_info(*Compiler.Code_Node) return false;
    expr := item.value_pointer.(**Compiler.Code_Node).*;
    Program_Print.print_expression(*sb, expr);
    return true;
}

code_printer :: (sb: *Basic.String_Builder, item: Any, user_data: *void = null) -> bool #compile_time {
    if item.type != type_info(Code) return false;
    code := item.value_pointer.(*Code).*;
    cn   := Compiler.compiler_get_nodes(expr);
    Program_Print.print_expression(*sb, cn);
    return true;
}

Memory_Size :: struct {
    bytes: int;
    format: Basic.FormatFloat;
}

memory_size_printer :: (sb: *Basic.String_Builder, item: Any, user_data: *void) -> bool {
    if item.type != type_info(Memory_Size) return false;
    using item.value_pointer.(*Memory_Size);
    
    KB :: 1024;
    MB :: 1024*KB;
    GB :: 1024*MB;
    
    suffix: string;
    float_value: float;
    
    if bytes >= GB {
        suffix = "GiB";
        float_value = bytes.(float) / GB;
    } else if bytes >= MB {
        suffix = "MiB";
        float_value = bytes.(float) / MB;
    } else {
        suffix = "KiB";
        float_value = bytes.(float) / KB;
    }
    
    fmt := format;
    fmt.value = float_value;
    Basic.print_item_to_builder(sb, fmt, inside_struct_or_array = false);
    Basic.append(sb, suffix);
    
    return true;
}

table_content_printer :: (sb: *Basic.String_Builder, item: Any, user_data: *void) -> bool {
    info := item.type.(*Type_Info_Struct);
    if info.type != .STRUCT || info.name != "Table" return false;
    
    key_type   := (*info.constant_storage[info.specified_parameters[0].offset_into_constant_storage]).(**Type_Info).*;
    value_type := (*info.constant_storage[info.specified_parameters[1].offset_into_constant_storage]).(**Type_Info).*;
    entry_type := (*info.constant_storage[info.members[4].offset_into_constant_storage]).(**Type_Info_Struct).*;
    
    // extract the fields we care about
    using item.value_pointer.(*struct {
        count: int;
        _: int; _: int; _: Allocator;
        entries: []u8;
    });
    
    key, value: Any;
    key.type   = key_type;
    value.type = value_type;
    
    format := *context.print_style.default_format_struct;
    
    if format.draw_type_name then Basic.append(sb, "Table");
    Basic.append(sb, format.begin_string);
    
    use_newlines    := false;
    long_form_limit := format.use_long_form_if_more_than_this_many_members;
    printable_count := 0;
    long_form       := false;
    if (long_form_limit < 0) || (count > long_form_limit) {
        long_form    = true;
        use_newlines = format.use_newlines_if_long_form;
    }
    
    first := true;
    context.print_style.indentation_depth += 1;
    if count {
        for 0..entries.count-1 {
            entry := entries.data+(entry_type.runtime_size*it);
            hash  := (cast(*u32)entry).*;
            if hash >= HT.FIRST_VALID_HASH {
                key.value_pointer   = entry+entry_type.members[1].offset_in_bytes;
                value.value_pointer = entry+entry_type.members[2].offset_in_bytes;
                
                if use_newlines {
                    if first { Basic.append(sb, "\n"); first = false; }
                    Basic.append_indentation(sb, format);
                }
                
                if long_form {
                    Basic.print_item_to_builder(sb, key);
                    Basic.append(sb, format.separator_between_name_and_value);
                }
                
                Basic.print_item_to_builder(sb, value);
                Basic.append(sb, ifx long_form
                    then format.long_form_separator_between_fields
                    else format.short_form_separator_between_fields
                );
                
                if use_newlines Basic.append(sb, "\n");
            }
        }
    }
    context.print_style.indentation_depth -= 1;
    
    // if !first && use_newlines then Basic.append_indentation(sb, format);
    if use_newlines Basic.append_indentation(sb, format);
    Basic.append(sb, format.end_string);
    
    return true;
}


#if OS == .WINDOWS {
    fuck :: true;
    create_smooth_resize_window :: (
        width: int, height: int, name: string,
        update_frame: () -> (),
        last_time_pointer: *float64,  // pointer to a last_time value that gets updated every time update_frame is called
        desired_framerate: int,
    ) -> Window_Creation.Window_Type {
        #if !fuck {
        moving_window_framerate = desired_framerate;
        window_proc             = context.input_handler.window_proc;
        update_proc             = update_frame;
        saved_context           = *context;
        context.input_handler.window_proc = my_window_proc;
        }
        
        Windows.SetProcessDPIAware();        
        Windows.timeBeginPeriod(1); // Windows is very bad at thread-switching by default unless you do this. Sad.
        
        hwnd = Window_Creation.create_window(width, height, name);
        last_time = last_time_pointer;
        
        #if !fuck {
        // Start a thread that makes the application render whenever the windows message pump is stalled.
        Basic.Initialize(*windows_update_thread);
        ok := T.thread_init(*windows_update_thread, windows_update_thread_function);
        Basic.assert(ok, "Failed to init thread!");
        T.thread_start(*windows_update_thread);
        }
        
        return hwnd;
    }
    
    sleep_to_next_frame :: (wanted_framerate: int) {
        Basic.assert(xx last_time, "This only works if you created the window with create_smooth_resize_window!");
        
        // Calculate how long we need to sleep to hit the wanted_framerate, sleep that many milliseconds -1ms for good measure.
        delta_seconds_since_last_frame := Basic.seconds_since_init() - last_time.*;
        
        target_delta_in_seconds := 1.0 / wanted_framerate;
        seconds_to_wait := target_delta_in_seconds - delta_seconds_since_last_frame;
        milliseconds_to_wait := cast(s32)(1000*seconds_to_wait) - 1; // 1ms margin
        if milliseconds_to_wait < 0 then milliseconds_to_wait = 0;
    
        Basic.sleep_milliseconds(milliseconds_to_wait);
    }
    
    #scope_module
    Windows :: #import "Windows";
    
    // We store the original context.input_handler.window_proc in existing_window_proc,
    // so we can call it from our function my_window_proc() which we are replacing context.input_handler.window_proc with
    // setup_context_proc: () -> ();
    window_proc: (hwnd: Windows.HWND, message: u32, wParam: Windows.WPARAM, lParam: Windows.LPARAM) -> s64 #c_call;
    update_proc: () -> ();
    saved_context: *#Context;
    is_dragging_window := false;
    
    windows_update_thread: T.Thread;
    hwnd: Windows.HWND;
    last_time: *float64; // Value you update in update_proc to measure times between frames

    // This is the Windows message pump. we intecept a few messages here, but pass the rest on to existing_window_proc
    my_window_proc :: (hwnd: Windows.HWND, message: u32, wParam: Windows.WPARAM, lParam: Windows.LPARAM) -> s64 #c_call {
        WM_ENTERSIZEMOVE :: 0x0231;
        WM_EXITSIZEMOVE  :: 0x0232;
        if message == {
        case WM_ENTERSIZEMOVE; is_dragging_window = true;  return 0;
        case WM_EXITSIZEMOVE;  is_dragging_window = false; return 0;
        case Windows.WM_PAINT; push_context saved_context {
            Windows.ValidateRect(hwnd, null); // Notify Windows we have rendered our application
            update_proc();
            return 0;
        }
        case Windows.WM_ERASEBKGND; return 1; // Notify Windows we have erased our background, if we do not, the window will flicker during move
        }
        return window_proc(hwnd, message, wParam, lParam);
    }
    
    DEFAULT_FRAME_TIME :: 1.0/30;
    get_vsync_frame_time :: () -> float {
        using Windows;
        
        QPC_TIME        :: u64;
        DWM_FRAME_COUNT :: u64;
        UNSIGNED_RATIO  :: struct {
            uiNumerator   : u32;
            uiDenominator : u32;
        }
        DWM_TIMING_INFO :: struct {
            cbSize                    : u32 #align 1;
        
            rateRefresh               : UNSIGNED_RATIO #align 1;
            qpcRefreshPeriod          : u64 #align 1;
        
            rateCompose               : UNSIGNED_RATIO #align 1;
            qpcVBlank                 : u64 #align 1;
        
            cRefresh                  : u64 #align 1;
            cDXRefresh                : u32 #align 1;
        
            qpcCompose                : u64 #align 1;
            cFrame                    : u64 #align 1;
            cDXPresent                : u32 #align 1;
        
            cRefreshFrame             : u64 #align 1;
            cFrameSubmitted           : u64 #align 1;
            cDXPresentSubmitted       : u32 #align 1;
        
            cFrameConfirmed           : u64 #align 1;
            cDXPresentConfirmed       : u32 #align 1;
        
            cRefreshConfirmed         : u64 #align 1;
            cDXRefreshConfirmed       : u32 #align 1;
        
            cFramesLate               : u64 #align 1;
            cFramesOutstanding        : u32 #align 1;
        
            cFrameDisplayed           : u64 #align 1;
            qpcFrameDisplayed         : u64 #align 1;
        
            cRefreshFrameDisplayed    : u64 #align 1;
            cFrameComplete            : u64 #align 1;
            qpcFrameComplete          : u64 #align 1;
        
            cFramePending             : u64 #align 1;
            qpcFramePending           : u64 #align 1;
        
            cFramesDisplayed          : u64 #align 1;
            cFramesComplete           : u64 #align 1;
            cFramesPending            : u64 #align 1;
            cFramesAvailable          : u64 #align 1;
            cFramesDropped            : u64 #align 1;
            cFramesMissed             : u64 #align 1;
        
            cRefreshNextDisplayed     : u64 #align 1;
            cRefreshNextPresented     : u64 #align 1;
            cRefreshesDisplayed       : u64 #align 1;
            cRefreshesPresented       : u64 #align 1;
            cRefreshStarted           : u64 #align 1;
        
            cPixelsReceived           : u64 #align 1;
            cPixelsDrawn              : u64 #align 1;
            cBuffersEmpty             : u64 #align 1;
        };
        
        dwmapi :: #library,system "dwmapi";
        DwmGetCompositionTimingInfo :: (hwnd: HWND, pTimingInfo: *DWM_TIMING_INFO) -> HRESULT #foreign dwmapi;
        
        // Get DWM composition timing info
        info: DWM_TIMING_INFO;
        info.cbSize = size_of(DWM_TIMING_INFO);
        
        hr := DwmGetCompositionTimingInfo(null, *info);
        if FAILED(hr) {
        text := System.get_error_string(xx,no_check hr);
            Basic.log_error("DwmGetCompositionTimingInfo failed (%) %", hr, text);
            return DEFAULT_FRAME_TIME;
        }
        
        if info.qpcRefreshPeriod <= 0 {
            Basic.log_error("qpcRefreshPeriod is invalid or zero");
            return DEFAULT_FRAME_TIME;
        }
        
        // Convert QPC ticks to seconds
        freq: LARGE_INTEGER;
        if !QueryPerformanceFrequency(*freq.QuadPart) {
            Basic.log_error("QueryPerformanceFrequency failed");
            return DEFAULT_FRAME_TIME;
        }
        
        if freq.QuadPart <= 0 {
            Basic.log_error("QueryPerformanceFrequency returned invalid frequency");
            return DEFAULT_FRAME_TIME;
        }
        
        frame_time := cast(float)info.qpcRefreshPeriod / cast(float)freq.QuadPart;
        return frame_time;
    }
    
    moving_window_framerate: int;
    windows_update_thread_function :: (thread: *T.Thread) -> s64 {
        user32 :: #system_library "user32";
        InvalidateRect :: (hWnd: Windows.HWND, rect: *Windows.RECT, erase: bool) -> bool #foreign user32;
        while (hwnd) {
            delta_seconds_since_last_frame := Basic.seconds_since_init() - last_time.*;
            target_delta_in_seconds := 1.0/moving_window_framerate;
            // target_delta_in_seconds := ifx moving_window_framerate
            //     then 1.0/moving_window_framerate
            //     else get_vsync_frame_time();

            // If for any reason the application is late to update, we issue an update from this thread.
            // Will when something has stalled the message pump. For instance when the user has opened the System Menu
            force_update := delta_seconds_since_last_frame > target_delta_in_seconds + 0.002; // Add some margin here 0.002 sec, we only want to use this path when necessary

            if   is_dragging_window || force_update
            then InvalidateRect(hwnd, null, false); // Will make windows send WM_PAINT so we can run update_proc()
            
            sleep_to_next_frame(moving_window_framerate);
        }
        return 0;
    }
    #scope_export
} else {
    create_smooth_resize_window :: create_window;
}

#scope_file
Basic           :: #import "Basic";
System          :: #import "System";
Hash            :: #import "Hash";
Compiler        :: #import "Compiler";
Program_Print   :: #import "Program_Print";
Window_Creation :: #import "Window_Creation";
HT              :: #import "Hash_Table";
T               :: #import "Thread";

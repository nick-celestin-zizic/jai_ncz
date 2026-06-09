SQLITE_PATH :: "source";


Platform :: struct {
    os   : Operating_System_Tag;
    cpu  : CPU_Tag;
    link : enum { BOTH; STATIC; DYNAMIC; };
}

SUPPORTED_PLATFORMS :: Platform.[
    { .WINDOWS, .X64,   .DYNAMIC },
    { .ANDROID, .ARM64, .DYNAMIC },
];

get_platform :: (os: Operating_System_Tag, cpu: CPU_Tag) -> bool, Platform {
    for SUPPORTED_PLATFORMS if it.os == os  && it.cpu == cpu return true, it;
    return false, {};
}

get_platform_name :: (using platform: Platform) -> (os: string, cpu: string, linkage: string) {
    os_name  := to_lower_copy(type_info(type_of(os)).names[os]);
    cpu_name := to_lower_copy(type_info(type_of(cpu)).names[cpu]);
    linkage: string;
    if #complete link == {
    case .BOTH;    linkage = "";
    case .STATIC;  linkage = ",no_dll";
    case .DYNAMIC; linkage = ",no_static_library";
    }
    return os_name, cpu_name, linkage;
}

DECLARATIONS_TO_OMIT :: string.[
];

#run {
    set_build_options_dc(.{do_output=false});
    if !generate_bindings() {
        compiler_set_workspace_status(.FAILED);
    }
}

using options: struct {
    target_os     := OS;
    target_cpu    := CPU;
    compile       := false;
    compile_debug := false;
};

Command_Line :: #import "Command_Line";

// TODO: do arg parsing outside of generate_bindings so that we can eventually do a loop and build all targets
generate_bindings :: () -> bool {
    args := get_build_options().compile_time_command_line;
    ok :, options   = Command_Line.parse_arguments(type_of(options), args=args);
    ok =, platform := get_platform(target_os, target_cpu);
    if !ok {
        lib_path, cpu_extension, link_modifier := get_platform_name({target_os, target_cpu, .BOTH});
        log_error("Platform `%_%` is not currently supported!", lib_path, cpu_extension);
        return false;
    }
    
    os_folder, cpu_extension, link_modifier := get_platform_name(platform);
    lib_path := sprint("%/bin/%", os_folder, cpu_extension);
    if !make_directory_if_it_does_not_exist(os_folder, recursive=true) return false;
    
    if compile {
        src_files: [..] string;
        array_add(*src_files, sprint("%/sqlite3.c", SQLITE_PATH));
        make_directory_if_it_does_not_exist(lib_path);
        lib_name := sprint("%/sqlite3", lib_path);
        extra: [..] string;
        if platform.os == .ANDROID {
            Android :: #import "Android/Toolchain";
            _, target_triple_with_sdk := Android.get_android_target_triple(platform.cpu);
            array_add(*extra, "-target", target_triple_with_sdk);
        }
        
        if #complete platform.link == {
        case .BOTH; {
            build_cpp_static_lib(lib_name, ..src_files, target=platform.os, debug=compile_debug, extra=extra);
            build_cpp_dynamic_lib(lib_name, ..src_files, target=platform.os, debug=compile_debug, extra=extra);
        }
        case .STATIC;  build_cpp_static_lib(lib_name, ..src_files, target=platform.os, debug=compile_debug, extra=extra);
        case .DYNAMIC; build_cpp_dynamic_lib(lib_name, ..src_files, target=platform.os, debug=compile_debug, extra=extra);
        }
    }
    
    output_filename: string;
    opts: Generate_Bindings_Options;
    {
        using opts;
        os  = platform.os;
        cpu = platform.cpu;
        
        generate_library_declarations = false;
        output_filename = sprint("%1/%1.jai", os_folder);
        
        array_add(*library_search_paths, lib_path);
        array_add(*libraries, {"sqlite3", "sqlite3_lib"});
        array_add(*include_paths, SQLITE_PATH);
        array_add(*source_files, sprint("%/sqlite3.h", SQLITE_PATH));
        array_add(*extra_clang_arguments, "-x", "c");
        
        visitor = sqlite_visitor;
        
        try_to_preserve_comments = true;
        generate_compile_time_struct_checks = false;
    }
    
    if !generate_bindings(opts, output_filename) {
        log_error("Could not generate bindings for platform %_%", os_folder, cpu_extension);
        return false;
    }
    
    // we also generate a bindings.jai file that just loads the appropriate generated bindings since
    // the module.jai is an actual module that does a bunch of stuff
    // TODO: this should be moved out of this proc for when we do the abovementioned refactor
    sb: String_Builder;
    
    for SUPPORTED_PLATFORMS {
        os_folder, cpu_extension, link_modifier := get_platform_name(it);
        print(*sb, #string _JAI
#if OS == .%1 && CPU == .%2 {
    sqlite3_lib :: #library%3 "%4/bin/%5/sqlite3";
    #load "%4/%4.jai";
} else
        _JAI, it.os, it.cpu, link_modifier, os_folder, cpu_extension);
    }
    
    print(*sb, "#assert false \"This OS/CPU combination is not supported!\";");
    
    return write_entire_file("bindings.jai", *sb);
}

#scope_file

sqlite_visitor :: (decl: *Declaration, parent_decl: *Declaration) -> Declaration_Visit_Result { 
    if !parent_decl {
        if array_find(DECLARATIONS_TO_OMIT, decl.name) {
            decl.decl_flags |= .OMIT_FROM_OUTPUT;
            return .STOP;
        }
    }

    return .RECURSE;
}

#import "Basic";
#import "Bindings_Generator";
#import "BuildCpp";
#import "Compiler";
#import "File";
#import "String";
#import "System";

// This is a little plugin that searches for #library,no_static_library directives in your program and copies the 
// dynamic libraries into the output_path so that you do not need to copy them over manually. You should probably
// only run this every once in a while (i.e. when recompiling the source library or adding a new one to your project).

get_plugin :: () -> *Metaprogram_Plugin { return *plugin; }

copy_dynamic_library :: (_: *Metaprogram_Plugin, message: *Message) {
    if message.kind == .TYPECHECKED {
        decls := message.(*Message_Typechecked).declarations;
        for decls {
            decl := it.expression;
            lib  := decl.expression.(*Code_Directive_Library);
            if decl.flags & .IS_GLOBAL
            && decl.flags & .IS_CONSTANT
            && lib.kind  == .DIRECTIVE_LIBRARY
            &&   lib.library_flags & .STATIC_LIBRARY_UNAVAILABLE
            && !(lib.library_flags & .IS_SYSTEM_LIBRARY)
            && !(lib.library_flags & .DYNAMIC_LIBRARY_UNAVAILABLE)
            {
                push_allocator(temp);
                auto_release_temp();
                
                options := get_build_options(message.workspace);
                extension: string = ---;
                if options.os_target == {
                case .WINDOWS; extension = ".dll";
                case .MACOS; #through; case .IOS;     extension = ".dylib";
                case .LINUX; #through; case .ANDROID; extension = ".so";
                case; compiler_report(tprint("[Library_Copier] Unsupported operating system %.", options.os_target));
                }
                
                import  := lib.enclosing_load.fully_pathed_filename;
                lib_src := join(path_strip_filename(import), lib.name, extension);
                lib_dst := join(options.output_path, "/", path_filename(lib.name), extension);
                if !copy_file(lib_src, lib_dst) compiler_report(tprint(
                    "[Library_Copier] Could not copy dynamic library % to %.", lib_src, lib_dst
                ));
                log("[Library_Copier] Copied: % -> %", lib_src, lib_dst);
            }
        }
    }
}

#scope_module

// We hold not workspace specific state so we can use a global plugin like Check does
plugin := Metaprogram_Plugin.{ message = copy_dynamic_library };

#import "Basic";
#import "Compiler";
#import "String";
#import "File_Utilities";

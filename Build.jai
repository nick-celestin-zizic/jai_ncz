/*
    This is a module that makes compiling projects the way I like more ergonomic.
    NOTE: Since I typically only add_build_file once per workspace (the main.jai usually)
          (and you need to call plugin.before_intercept and compiler_begin_intercept before add_build_file)
          I use Build_Options.user_data_string to indicate the path of a build file to add.
          This path *must* be absolute (use sprint/join with #filepath from you metaprogram to
          ensure this)! We will assert that you provide this string when you call compile().
    
    Usage looks something like:
    
    add_plugin("Check"); // plugin is run for all workspaces
    
    w1 := add_workspace("Some Workspace");
    o1 := get_build_options(w1);
    add_plugin(w1, "Autorun"); // plugin is tied to this specific workspace
    o1.user_data_string = join(#filepath, "main.jai");
    // Set other options...
    set_build_options(o1, w1);
    
    w2 := add_workspace("Another Workspace");
    options := add_plugin(w, "Plugin_With_Options");
    array_add(options, "-option", "42");
    o2 := get_build_options(w2);
    o2.user_data_string = join(#filepath, "tests.jai");
    set_build_options(o2, w2);
    
    // Make more workspaces... You get the idea...
    
    // launch and wait for all of the created workspaces
    compile();
*/

// If you pass this to add_plugin we hook that metaprogram plugin into all workspaces.
// This is useful for plugins that do not have any workspace specific state like Check.
ALL_WORKSPACES : Workspace : -1;

workspaces: [..]Workspace;
add_workspace :: (name: string, loc := #caller_location) -> Workspace #compile_time {
    w := compiler_create_workspace(name);
    assert(w > 0, "Could not create workspace!", loc=loc);
    array_add(*workspaces, w);
    return w;
}

plugins_to_create: [..]Plugin_To_Create;
add_plugin :: (w: Workspace, name: string, options: ..string) -> *[..]string #compile_time {
    p := array_add(*plugins_to_create);
    p.name, p.workspace = name, w;
    array_add(*p.options, ..options);
    return *p.options; // @Warning Subsequent calls to add_plugin may invalidate this pointer!
}

plugins: [..]*Metaprogram_Plugin;
add_plugin :: (w: Workspace, plugin: *Metaprogram_Plugin) {
    // I have this overload so that you can do the type of metaprogramming you
    // would normally do when you manage the intercept loop yourself. This way
    // you do not need to factor all of your metaprogram code into modules.
    // Just keep in mind that plugins added this way do not have their init()
    // called and do not handle options in any way. If your inlined plugin
    // is configurable you should just have a procedure that configures it
    // and pass the result into this procedure..
    // i.e make_my_plugin :: (num_foozles: int) -> *My_Plugin
    // add_plugin(w, make_my_plugin(foozles_based_on_some_criteria_or_command_line_options));
    plugin.workspace = w;
    array_add(*plugins, plugin);
}

// If you want to quit your metaprogram without calling compile() (like when a building a c library fails)
// you will get an annoying error about the PLUGIN_INIT_STRING #placeholder not being filled. This
// procedure just fills it with an empty string and sets the workspace status to .FAILED for your convenience
do_not_compile :: () #compile_time {
    if !plugin_placeholder_filled {
        plugin_placeholder_filled = true;
        add_build_string("PLUGIN_INIT_STRING :: \"\";\n", -1, MY_MODULE_SCOPE);
    }
    compiler_set_workspace_status(.FAILED);
}

compile :: (add_plugin_names := true, loc := #caller_location) #compile_time {
    defer {
        // doing this is kinda pointless since you can't call compile() multiple
        // times from a single build script due to the PLUGIN_INIT_STRING stuff...
        array_reset(*workspaces);
        array_reset(*plugins_to_create);
        array_reset(*plugins);
    }
    
    assert(!plugin_placeholder_filled,
        "Attempted to call compile() with a filled #placeholder PLUGIN_INIT_STRING. This happens when calling compile() multiple times from the same metaprogram or by calling compile() after calling do_not_compile().",
        loc=loc
    );
    
    // If we try to run the intercept loop with no workspaces the compiler panics at compiler_wait_for_message....
    if !workspaces {
        log("No workspaces to compile. Doing nothing...");
        plugin_placeholder_filled = true;
        add_build_string("PLUGIN_INIT_STRING :: \"\";\n", -1, MY_MODULE_SCOPE);
        return;
    }
    
    ok := init_plugins(plugins_to_create, *plugins);
    assert(ok, "\nCould not init plugins!", loc=loc);
    plugin_placeholder_filled = true;
    
    sb: String_Builder;
    flags: Intercept_Flags;
    for plugins if it.before_intercept it.before_intercept(it, *flags);
    for workspaces compiler_begin_intercept(it, flags);
    for plugins if it.add_source it.add_source(it);
    for workspaces {
        if add_plugin_names {
            append(*sb, "METAPROGRAM_PLUGINS :: string.[");
            for  p: plugins_to_create
            if   p.workspace == it
            ||   p.workspace == ALL_WORKSPACES
            then print(*sb, "\"%\", ", p.name);
            append(*sb, "];\n");
            add_build_string(builder_to_string(*sb,, temp), it, loc=loc);
        }
        
        entry_point := get_build_options(it).user_data_string;
        assert(xx entry_point,
            "Workspace `%` did not set Build_Options.user_data_string to the main build file!",
            get_name(it), loc=loc
        );
        add_build_file(entry_point, it, loc=loc);
    }
    
    completed := 0;
    while true {
        m := compiler_wait_for_message();
        for plugins if it.message && (it.workspace == -1 || it.workspace == m.workspace) then it.message(it, m);
        if m.kind == .COMPLETE {
            completed += 1;
            if completed >= workspaces.count break;
        }
    }
    
    for workspaces compiler_end_intercept  (it);
    for plugins if it.finish   it.finish   (it);
    for plugins if it.shutdown it.shutdown (it);
}

// The Autorun proc has to be in the same module as the one that initializes the plugins so I am just gonna keep this here...
run_debugger :: (executable_path_without_extension: string, args: []string) {
    #if OS == .WINDOWS {
        executable_name := (#import "String").join(executable_path_without_extension, ".exe",, temp);
    } else {
        executable_name := executable_path_without_extension;
    }

    if args {
        log("[Autorun] Running: % with args %\n", executable_name, args);
    } else {
        log("[Autorun] Running: %\n", executable_name);
    }

    command: [..] string;
    #if OS == {
    case .WINDOWS; array_add(*command, "raddbg.exe", "-q", "--auto_run");
    case;          #assert false; // TODO: set appropriate debugger
    }
    
    array_add(*command, executable_name);
    array_add(*command, ..args);
    result := (#import "Process").run_command(..command);

    if result.exit_code != 0 {
        if result.type == {
            case .FAILED_TO_LAUNCH; compiler_report("[Autorun] Program failed to launch.");
            case .EXITED;           compiler_report(tprint("[Autorun] Program exited with code %.", result.exit_code));
            case .SIGNALED;         compiler_report(tprint("[Autorun] Program quit due to signal %.", result.signal));
            case;                   compiler_report(tprint("[Autorun] Unexpected result from running the program: %", result));
        }
    }
}

#scope_module

// This is copy pasted from modules/Metaprogram_Plugins. The only change being that I added a workspace member to
// Plugin_To_Create and removed the workspace parameter from init_plugins. This is because I am compiling multiple
// workspaces each with their own plugin instance, and the original implementation does not account for this and you
// end up with an error if you try to init_plugins multiple times with different workspaces.
Plugin_To_Create :: struct {
    name:      string;
    options:   [..] string;
    workspace: Workspace;
}

init_plugins :: (to_create: [] Plugin_To_Create, results: *[..] *Metaprogram_Plugin) -> (success: bool) {
    if !to_create {
        add_build_string("PLUGIN_INIT_STRING :: \"\";", w = -1, code=MY_MODULE_SCOPE);
        return true;
    }

    //
    // CODE is a little more verbose than it needs to be, but this is to give
    // a very clear error message in case a plugin author returns the wrong type
    // from get_plugin() for example.
    //
    // We format one version of this string for each name in 'names'.
    // It just does
    //
    //     array_add(result, (#import "Name").get_plugin());
    //
    // but it does this in 3 lines for easier debugging. Maybe that's unnecessary.
    //
    CODE :: #string DONE
        Plugin_%1 :: #import "%2"%3;
        p_%1: *Metaprogram_Plugin = Plugin_%1.get_plugin();
        p_%1.workspace = %4;
        array_add(results, p_%1);
    DONE

    // We use String_Builder to append these into one big string that we #insert:
    builder: String_Builder;
    append(*builder, "PLUGIN_INIT_STRING :: #string DONE\n");  // Start a #string directive.

    for to_create {
        // This name could have a parameter list attached. If so, put it after the quotes.
        // Otherwise, the whole string is the module name.
        module_name, parameters := my_split_from_left(it.name, #char "(");
        if !module_name {
            // No parameters; just use the whole string.
            module_name = it.name;
        }

        print_to_builder(*builder, CODE, it_index, module_name, parameters, it.workspace);     // Use CODE as the format string; fill in the name and index.
    }

    append(*builder, "\nDONE\n");                              // End the #string directive.

    s := builder_to_string(*builder);
    add_build_string(s, w = -1, code=MY_MODULE_SCOPE);

    // This assignment of 'proc' to my_init_plugins_part_2 is a bit of
    // an obscure wizard hack to get around the fact that #dynamic_specialize
    // does not yet work on procedures. We are able to do this assignment
    // without compiling the body yet; the body stalls on the #placeholder for
    // PLUGIN_INIT_STRING, which we just filled above. When we try to call the procedure,
    // the compile-time execution engine will stall us until PLUGIN_INIT_STRING
    // is compiled, at which point the placeholder is filled and we can continue.
    proc := my_init_plugins_part_2;
    success := proc(to_create, results);

    return success;
}

plugin_placeholder_filled := false;
#placeholder PLUGIN_INIT_STRING;

MY_MODULE_SCOPE :: #code {}; // This is here so we can insert the declaration of PLUGIN_INIT_STRING into the right place.

my_init_plugins_part_2 :: (to_create: [] Plugin_To_Create, results: *[..] *Metaprogram_Plugin) -> bool { // This procedure will block until we declare PLUGIN_INIT_STRING, then it'll build.
    #insert PLUGIN_INIT_STRING;

    //
    // Run the inits for all the various plugins...
    //

    assert(results.count >= to_create.count);
    offset := results.count - to_create.count;

    all_success := true;

    for p: results.* {
        c := ifx it_index >= offset then *to_create[it_index-offset];
        if p.init {
            success := p.init(p, c.options);
            if !success {
                all_success = false;
                log_error("Error when initializing metaprogram plugin %", c.name);
            }
            // all_success &&= success;
        } else if c && c.options {
            log_error("Plugin '%' takes no options, but these options were given: %\n", c.name, c.options);
            all_success = false;
        }
    }

    return all_success;
}

my_split_from_left :: (s: string, byte: u8) -> (left: string, right: string) {
    cursor := 0;
    while 1 {
        // If we hit the end, we didn't find it. Bail!
        if cursor >= s.count  return s, "";   // >= in case of data corruption.
        if s[cursor] == byte  break;

        cursor += 1;
    }

    left := s;
    left.count = cursor;

    return left, advance(s, cursor);
}

#import "Compiler";
#import "Basic";
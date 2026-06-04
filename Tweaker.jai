#scope_module
Basic          :: #import "Basic";
Compiler       :: #import "Compiler";
File           :: #import "File";
File_Utilities :: #import "File_Utilities";
GetRect        :: #import "GetRect_LeftHanded";
HT             :: #import "Hash_Table";
Hash           :: #import "Hash";
Math           :: #import "Math";
Sort           :: #import "Sort";
String         :: #import "String";
#scope_export

Tweaker_Theme :: struct {
    scroll                  : float;
    scrollable_region_theme : GetRect.Scrollable_Region_Theme;
    label_theme             : GetRect.Label_Theme;
    number_input_theme      : GetRect.Number_Input_Theme;
    slider_theme            : GetRect.Slider_Theme;
    color_picker_theme      : GetRect.Color_Picker_Theme;
    checkbox_theme          : GetRect.Checkbox_Theme;
}

// this wraps the tweak struct in a scrollable region
tweaker :: (
    content_rect :  GetRect.Rect,
    row_height   :  float,
    tweaks       :  *$T,
    theme        :  *Tweaker_Theme,
) #modify { return (*T).(**Type_Info).*.type == .STRUCT; } {
    state, inside := GetRect.begin_scrollable_region(content_rect, *theme.scrollable_region_theme);
    start_rect    := content_rect;
    start_rect.h   = row_height;
    row_rect      := GetRect.intersect(inside, start_rect);
    row_rect.y    -= theme.scroll;
    base          := tweaks.(*void);
    for type_info(T).members {
        if it.flags & .OVERLAY continue;
        tweaker(*row_rect, tweaks, it, theme);
    }
    GetRect.end_scrollable_region(state, 0, row_rect.y, *theme.scroll);
}

// r is modified to be placed at the next row
tweaker :: (r: *GetRect.Rect, base: *void, info: Type_Info_Struct_Member, using theme: *Tweaker_Theme) {
    value := Any.{info.type, base+info.offset_in_bytes};
    
    id := cast,no_check(s64) value.value_pointer;
    
    // TODO: checkbox.....
    name_rect, widget_rect := GetRect.cut_left(r, r.w*0.5, 1);
    handled := true;
    defer if handled {
        GetRect.label(name_rect, info.name, *label_theme);
        r.y += r.h;
    }
    
    if value.type == type_info(Math.Vector3) && Basic.array_find(info.notes, "Color") {
        // There is a bug in the getrect color picker where the number_inputs do not set loc and identifier
        // resulting in typing into one effecting all which sucks, but I do not want to fix that rn so beware!!
        // TODO: fix that bug ya bum and mail it in...
        old := GetRect.disable_the_duplicate_widget_error;
        GetRect.disable_the_duplicate_widget_error = true;
        defer GetRect.disable_the_duplicate_widget_error = old;
        
        color_picker_aspect_ratio :: 1.2;
        color_picker_rect := GetRect.Rect.{r.x, r.y+r.h, r.w, r.w*color_picker_aspect_ratio};
        as_vec3 := value.value_pointer.(*Math.Vector3);
        GetRect.color_picker(color_picker_rect, as_vec3, *color_picker_theme, identifier = id);
        r.y += color_picker_rect.h;
        return;
    }
    
    // Generate sliders and number inputs for all supported number types..
    // TODO: do something nicer than an assert...
    slider_prefix :: "Slider(";
    parse_slider_note :: (note: string) -> (min: float, max: float, step: float) #expand {
        ok: bool;
        rhs := String.advance(note, slider_prefix.count);
        
        min:, ok = String.parse_float(*rhs, ",");
        Basic.assert(ok, "Could not parse min in Slider not for %", info.name);
        
        Basic.assert(xx rhs, "Empty after min");
        Basic.assert(rhs[0] == ",", "Expected ',' after min '%'", rhs);
        String.advance(*rhs);
        
        max:, ok = String.parse_float(*rhs, ",");
        Basic.assert(ok, "Could not parse max in Slider not for %", info.name);
        
        Basic.assert(xx rhs, "Empty after max");
        Basic.assert(rhs[0] == ",", "Expected ',' after max");
        String.advance(*rhs);
        
        step:, ok = String.parse_float(*rhs, ",)");
        Basic.assert(ok, "Could not parse step in Slider not for %", info.name);
        
        Basic.assert(xx rhs, "Empty after step");
        Basic.assert(rhs[0] == ")", "Expected ')' after step");
        String.advance(*rhs);
        
        Basic.assert(!rhs);
        
        return min, max, step;
    }
    #insert -> string {
        Number :: struct { t: Type; min: string; max: string; };
        number_types :: Number.[
            { u8, "0", "Math.U8_MAX" },
            { s8, "Math.S8_MIN", "Math.S8_MAX" },
            
            { u16, "0", "Math.U16_MAX" },
            { s16, "Math.S16_MIN", "Math.S16_MAX" },
            
            { u32, "0", "Math.U32_MAX" },
            { s32, "Math.S32_MIN", "Math.S32_MAX" },
            
            // this causes slider_format_text_int_default() to choke sadge....
            // { u64, "0", "Math.U64_MAX" },
            
            { s64, "Math.S64_MIN", "Math.S64_MAX" },
            
            { float32, "Math.FLOAT32_MIN", "Math.FLOAT32_MAX" },
            
            // this causes slider() to choke when doing state.current_slide_setting = t; sadge...
            // { float64, "Math.FLOAT64_MIN", "Math.FLOAT64_MAX" },
        ];
        
        sb: Basic.String_Builder;
        for number_types {
            Basic.print(*sb, #string,\% _JAI
if value.type == type_info(%1) {
    as_number := value.value_pointer.(*%1);
    for info.notes if String.begins_with(it, slider_prefix) {
        min, max, step := parse_slider_note(it);
        GetRect.slider(widget_rect, as_number, xx min, xx max, xx step, *slider_theme, identifier = id); 
        return;
    }
    GetRect.number_input(widget_rect, Basic.tprint("\%", value), as_number, %2, %3, *number_input_theme, identifier = id);
    return;
}
            _JAI, it.t, it.min, it.max);
        }
        return Basic.builder_to_string(*sb);
    }
    
    if info.type.type == .STRUCT {
        handled = false; // we will advance r ourselves
        tis := value.type.(*Type_Info_Struct);
        new_base := value.value_pointer;
        for member: tis.members {
            if member.flags & .OVERLAY continue;
            new_info := member;
            new_info.notes = ifx new_info.notes else info.notes; // this lets you tag a Vector4 with a Slider note and have all members be sliders
            new_info.name  = Basic.tprint("%.%", info.name, member.name);
            tweaker(r, new_base, new_info, theme);
        }
        return;
    }
    
    // just draw a label for unsupported types instead of crashing or spamming an error....
    handled = false;
    GetRect.label(r, Basic.tprint("%: %", info.name, (*value.type).(*Type).*), *label_theme);
    r.y += r.h;
}

modify_source_code_of_anynomous_tweak_struct_with_current_values :: (tweaks: $T, $cc := #caller_code) -> bool {
    using Basic;
    
    Loc :: struct { l0, c0, l1, c1: s32; }
    Mod :: struct {
        filename: string;
        modtime: Apollo_Time;
        size: s64;
        locs: []Loc;
    }
    mod :: #run -> Mod {
        using Compiler;
        node := compiler_get_nodes(cc).(*Code_Procedure_Call);
        loc  := make_location(node);
        if node.kind != .PROCEDURE_CALL        then compiler_report("TODO: nice error", loc=loc);
        if node.arguments_unsorted.count != 1  then compiler_report("TODO: nice error", loc=loc);
        
        info := type_info(T);
        if info.type != .STRUCT                   then compiler_report("TODO: nice error", loc=loc);
        if !node.arguments_unsorted[0].expression then compiler_report("TODO: nice error", loc=loc);
        
        ident := node.arguments_unsorted[0].expression.(*Code_Ident);
        if ident.kind != .IDENT then compiler_report("TODO: nice error", loc=loc);
        
        modtime, size, ok := File_Utilities.file_modtime_and_size(ident.enclosing_load.fully_pathed_filename);
        if !ok then compiler_report("TODO: nice error", loc=loc);
        
        decl := ident.resolved_declaration;
        if !decl           then compiler_report("TODO: nice error", loc=loc);
        if !decl.type_inst then compiler_report("TODO: nice error", loc=loc);
        
        type := decl.type_inst.type_valued_expression.(*Code_Struct);
        if type.kind != .STRUCT                           then compiler_report("TODO: nice error", loc=loc);
        if !type.block                                    then compiler_report("TODO: nice error", loc=loc);
        if type.block.members.count != info.members.count then compiler_report("TODO: nice error", loc=loc);
        
        locs: [..]Loc;
        array_reserve(*locs, info.members.count);
        for type.block.members {
            decl := it.(*Code_Declaration);
            if  decl.kind != .DECLARATION  then compiler_report("TODO: nice error", loc=loc);
            if !decl.type_inst             then compiler_report("TODO: nice error", loc=loc);
            if !decl.expression            then compiler_report("TODO: nice error", loc=loc);
            if  decl.flags                 then compiler_report("TODO: nice error", loc=loc);
            using decl.expression;
            array_add(*locs, {l0, c0, l1, c1});
        }
        
        return {ident.enclosing_load.fully_pathed_filename, modtime, size, locs};
    };
    
    modtime, size, ok := File_Utilities.file_modtime_and_size(mod.filename);
    if !ok || modtime != mod.modtime || size != mod.size || type_info(T).members.count != mod.locs.count {
        log_error("File % was modified after it was compiled so we cannot safely modify it!", mod.filename);
        return false;
    }
    
    full_data, success := File.read_entire_file(mod.filename,, temp);
    if !success {
        log_error("Unable to open file '%' for reading!", mod.filename);
        return false;
    }

    lines := String.split(full_data, "\n",, temp);
    if lines {
        // 'split' would give us an empty string at the end if the file
        // ends in a newline, so let's get rid of that.
        if lines[lines.count-1] == "" {
            lines.count -= 1;
        }
    }

    builder: String_Builder;

    line_cursor := 0;
    character_cursor := 0;
    
    base := (*tweaks).(*void);
    for single: mod.locs {
        l0 := single.l0 - 1;  // Zero-based instead of one-based.
        while line_cursor < l0 {
            line := lines[line_cursor];
            line = advance(line, character_cursor);
            
            append(*builder, line);
            append(*builder, "\n");

            line_cursor += 1;
            character_cursor = 0;
        }

        // Do this line up to c0...
        c0 := single.c0 - 1;  // Zero-based...
        
        to_write := c0 - character_cursor;
        assert(to_write >= 0);

        if to_write > 0 {
            pre := lines[line_cursor];
            pre = advance(pre, character_cursor);
            pre.count = to_write;
            append(*builder, pre);

            character_cursor = c0;  // Maybe unnecessary because we rewrite character_cursor below.
        }
        
        // Append the replacement string...
        // TODO: special handling for enums where we do prepend with a "."
        info := type_info(T).members[it_index];
        any  := Any.{ info.type, base+info.offset_in_bytes };
        print_item_to_builder(*builder, any,, print_style = {}); // use default print style

        c1 := single.c1 - 1;  // Zero-based...
        character_cursor = c1;  // Skip to the part after the source string.
    }

    while line_cursor < lines.count {  // Any lines that come after all rewrites.
        // @Copypasta from above. Factor this together?
        line := lines[line_cursor];
        line = advance(line, character_cursor);
        
        append(*builder, line);
        append(*builder, "\n");

        line_cursor += 1;
        character_cursor = 0;
    }
    
    
    if !builder_string_length(*builder) {
        log_error("Avoiding some goof where we erase files for no reason. This is just paranoia, shouldn't happen.");
        return false;
    }
    
    return File.write_entire_file(mod.filename, *builder);
}
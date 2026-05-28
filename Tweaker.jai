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

push_state :: (var: Code, val := #code,null) #expand {
    old := (#insert var);
    #if val then (#insert var) = (#insert val);
    `defer (#insert var) = old;
}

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

// We define this color type so that you can have vec3s that can be normal inputs or color pickers
Color  :: #type,isa Math.Vector3;
Slider :: struct (T: Type) { #as value: T; min, max, step: T; }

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
        // The compiletime-runtime double reacharound is kinda lame and a 999 violation, but whatever....
        tweaker_row(*row_rect, Any.{it.type, base+it.offset_in_bytes}, it.name, theme);
    }
    GetRect.end_scrollable_region(state, 0, row_rect.y, *theme.scroll);
}

// r is modified to be placed at the next row
tweaker_row :: (r: *GetRect.Rect, value: Any, name: string, using theme: *Tweaker_Theme) {
    id := cast,no_check(s64) value.value_pointer;
    defer r.y += r.h;
    
    // TODO: checkbox.....
    
    name_rect, widget_rect := GetRect.cut_left(r, r.w*0.5, 1);
    GetRect.label(name_rect, name, *label_theme);
    
    if value.type == type_info(Color) {
        // There is a bug in the getrect color picker where the number_inputs do not set loc and identifier
        // resulting in typing into one effecting all which sucks, but I do not want to fix that rn so beware!!
        // TODO: fix that bug ya bum and mail it in...
        push_state(GetRect.disable_the_duplicate_widget_error, true);
        color_picker_aspect_ratio :: 1.2;
        color_picker_rect := GetRect.Rect.{r.x, r.y+r.h, r.w, r.w*color_picker_aspect_ratio};
        as_vec3 := value.value_pointer.(*Math.Vector3);
        GetRect.color_picker(color_picker_rect, as_vec3, *color_picker_theme, identifier = id);
        r.y += color_picker_rect.h;
        return;
    }
    
    // Maybe this vector stuff is a bit silly and the user should just have sepererate tweaks for each component.....
    if value.type == type_info(Math.Vector2) {
        x_rect, y_rect := GetRect.cut_left(widget_rect, widget_rect.w/2);
        as_vec2 := value.value_pointer.(*Math.Vector2);
        GetRect.number_input(x_rect, Basic.tprint("%", as_vec2.x), *as_vec2.x, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        GetRect.number_input(y_rect, Basic.tprint("%", as_vec2.y), *as_vec2.y, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        return;
    }
    
    if value.type == type_info(Math.Vector3) {
        x_rect, rest   := GetRect.cut_left(widget_rect, widget_rect.w/3);
        y_rect, z_rect := GetRect.cut_left(rest, rest.w/2);
        as_vec3 := value.value_pointer.(*Math.Vector3);
        GetRect.number_input(x_rect, Basic.tprint("%", as_vec3.x), *as_vec3.x, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        GetRect.number_input(y_rect, Basic.tprint("%", as_vec3.y), *as_vec3.y, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        GetRect.number_input(z_rect, Basic.tprint("%", as_vec3.z), *as_vec3.z, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        return;
    }
    
    if value.type == type_info(Math.Vector4) {
        rest := widget_rect;
        x_rect:, rest    = GetRect.cut_left(rest, rest.w/4);
        y_rect:, rest    = GetRect.cut_left(rest, rest.w/3);
        z_rect:, w_rect := GetRect.cut_left(rest, rest.w/2);
        as_vec4 := value.value_pointer.(*Math.Vector4);
        GetRect.number_input(x_rect, Basic.tprint("%", as_vec4.x), *as_vec4.x, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        GetRect.number_input(y_rect, Basic.tprint("%", as_vec4.y), *as_vec4.y, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        GetRect.number_input(z_rect, Basic.tprint("%", as_vec4.z), *as_vec4.z, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        GetRect.number_input(w_rect, Basic.tprint("%", as_vec4.z), *as_vec4.w, Math.FLOAT32_MIN, Math.FLOAT32_MAX, *number_input_theme, identifier = id);
        return;
    }
    
    // Generate sliders and number inputs for all supported number types..
    #insert -> string {
        Number :: struct { t: Type; min: string; max: string; };
        number_types :: Number.[
            { u8, "0", "Math.U8_MAX" },
            { s8, "Math.S8_MIN", "Math.S8_MAX" },
            
            { u16, "0", "Math.U16_MAX" },
            { s16, "Math.S16_MIN", "Math.S16_MAX" },
            
            { u32, "0", "Math.U32_MAX" },
            { s32, "Math.S32_MIN", "Math.S32_MAX" },
            
            // { u64, "0", "Math.U64_MAX" }, // this causes slider_format_text_int_default() to choke sadge....
            { s64, "Math.S64_MIN", "Math.S64_MAX" },
            
            { float32, "Math.FLOAT32_MIN", "Math.FLOAT32_MAX" },
            // { float64, "Math.FLOAT64_MIN", "Math.FLOAT64_MAX" }, // this causes slider() to choke when doing state.current_slide_setting = t; sadge...
        ];
        
        sb: Basic.String_Builder;
        for number_types {
            Basic.print(*sb, #string,\% _JAI
if value.type == type_info(%1) {
    as_number := value.value_pointer.(*%1);
    GetRect.number_input(widget_rect, Basic.tprint("\%", value), as_number, %2, %3, *number_input_theme, identifier = id);
    return;
}
            _JAI, it.t, it.min, it.max);
            
            Basic.print(*sb, #string _JAI
if value.type == type_info(Slider(%1)) {
    as_slider := value.value_pointer.(*Slider(%1));
    GetRect.slider(widget_rect, *as_slider.value, as_slider.min, as_slider.max, as_slider.step, *slider_theme, identifier = id);
    return;
}
            _JAI, it.t, it.min, it.max);
        }
        return Basic.builder_to_string(*sb);
    }
    
    Basic.assert(false, "Unsupported widget_type %", (*value.type).(*Type).*);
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
        (#import "ncz/Util").set_printer();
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
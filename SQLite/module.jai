// #if OS == .WINDOWS {
//     #load "windows/windows.jai";
// } else #if OS == .MACOS {
//     #load "macos/macos.jai";
// } else #if OS == .LINUX {
//     #load "linux/linux.jai";
// }

#load "bindings.jai";

Generator_Options :: struct {
    // Since we open the dbs at compile time and we want the paths to be valid at runtime, you can pass in the
    // location where your existing databases (i.e. dbs without init scripts) are located.
    compile_time_db_path := "./";
    
    // Since we inject the code into the scope of the module that imports this module
    // we allow you to specify the module name for the case where you do a named import.
    // For example if you did SQL :: #import "SQLite"; you would need to pass "SQL" as the
    // sqlite_module. The same principle goes for basic and compiler since the generated code
    // uses those. If you leave these as the default the generated code will assume that you
    // imported those modules without a namespace.
    sqlite_module   := "";
    basic_module    := ""; // we only need log_error and array_add
    compiler_module := ""; // we only need get_type
}

Database_Schema :: struct {
    name: string; // name used for generated member of SQLite_Context.connections
    path: string; // sqlite3 uri to database
    init: string; // initialization sql. can be multiple procedures or empty if the database is expected to be on disk already
    procedures: []struct {
        header: Code;  // this is a constant declaration specifying the type of the query bindings and the resulting row type. For example `#code my_query :: (foo: int, bar: string) -> (Row_Type)`
        query: string; // the sql text of the query
    };
};

// These wrapper structs are used for initialize_context and execute_statement
Database :: struct {
    #as conn: *sqlite3;
    path: string;
    init: string;
}

Statement :: struct {
    #as stmt: *sqlite3_stmt;
    repr: string;
}

// Since we do so much checking at compile time we do not need to differentiate between all of the different types of sqlite
// errors. So most of the "high level" API provided by these bindings will return the generic SQLITE_ERROR and log more specific
// information. The exception to this rule is SQLITE_BUSY because that is a usage error that cannot be checked at compile time
// and needs to be handled separetely. We do not log anything when we get SQLITE_BUSY.
Result :: enum s32 {
    OK    :: SQLITE_OK;
    ERROR :: SQLITE_ERROR;
    BUSY  :: SQLITE_BUSY;
}

get_sqlite_error :: inline (status: s32) -> string         { return to_string(sqlite3_errstr(status));                  }
get_sqlite_error :: inline (db: *sqlite3) -> string        { return to_string(sqlite3_errmsg(db));                      }
get_sqlite_error :: inline (stmt: *sqlite3_stmt) -> string { return to_string(sqlite3_errmsg(sqlite3_db_handle(stmt))); }

get_sqlite_error_line :: (db: *sqlite3, sql: string) -> string {
    offset := sqlite3_error_offset(db);
    
    start := offset;
    while (start > 0) && (sql[start - 1] == "\n") start -= 1;

    end := offset;
    while (end < sql.count && sql[end] != "\n") end += 1;
    
    return { end - start, sql.data + start };
}

initialize_context :: (db: *Database, stmt: *Statement) -> (Result, *sqlite3, *sqlite3_stmt) {
    if !db.conn {
        new_db: *sqlite3;
        path := temp_c_string(xx db.path); // TODO: we kinda know this is constant (null terminated) but whatev
        flags : s32 = SQLITE_OPEN_READWRITE | SQLITE_OPEN_URI;
        if db.init flags |= SQLITE_OPEN_CREATE; // if there is no init script we should error inthe case of the db not existing
        status := sqlite3_open_v2(path, *new_db, flags , null);
        if status != SQLITE_OK {
            log_error("Could not open database with uri %: %", db.path, get_sqlite_error(status));
            return .ERROR, null, null;
        }
        
        if db.init {
            err: *u8;
            script := temp_c_string(xx db.init); // TODO: we kinda know this is constant (null terminated) but whatev
            status := sqlite3_exec(new_db, script, null, null, null);
            if status == {
            case SQLITE_OK; {
                db.conn = new_db;
            }
            case SQLITE_BUSY; {
                sqlite3_free(err);
                sqlite3_close(new_db);
                return .BUSY, null, null;
            }
            case; {
                log_error("Could not execute initialization script: %", to_string(err));
                sqlite3_free(err);
                sqlite3_close(new_db);
                return .ERROR, null, null;
            }
            }
        }
    }
    
    if !stmt.stmt {
        status := sqlite3_prepare_v2(db.conn, stmt.repr.data, xx stmt.repr.count, *stmt.stmt, null);
        if status == {
        case SQLITE_OK; // all good!
        case SQLITE_BUSY; {
            return .BUSY, null, null;
        }
        case; {
            log_error("Could not prepare statement `%`: %", stmt.repr, get_sqlite_error(db.conn));
            return .ERROR, null, null;
        }
        }
    }
    
    return .OK, db.conn, stmt.stmt;
}

// I am not a find of the current binding situation tbh and maybe the Any route would be nicer but idk....
execute_statement :: (
    database  : *Database,
    statement : *Statement,
    bind      : Code,
    on_row    : Code,
) -> Result #expand {
    status, db, stmt := initialize_context(database, statement);
    if status != .OK return status;
    
    defer {
        sqlite3_reset(stmt);
        #if bind sqlite3_clear_bindings(stmt);
    }
    
    #insert,scope() bind;
    
    while true {
        step_status := sqlite3_step(stmt);
        if step_status == {
        case SQLITE_BUSY; return .BUSY;
        case SQLITE_DONE; return .OK;
        case SQLITE_ROW;  #insert,scope() on_row;
        case; {
            log_error("Unexpected step status %: %", step_status, get_sqlite_error(db));
            return .ERROR;
        }
        }
    }
}

map_sqlite_type :: (type: string) -> bool, Type {
    if type == {
    case "TEXT";    return true,  string;
    case "INTEGER"; return true,  s64;
    case "REAL";    return true,  float64;
    case "BLOB";    return true,  []u8;
    case "DATE";    return true,  string;
    // sqlite3_column_decltype returns an empty string if it cannot determine the type
    // or if the column was declared with the type NULL. So we use void instead of any
    // so that the generated row types make sense.
    case "";        return true,  void;
    case;           return false, void;
    }
}

is_valid_parameter_type :: (ti: *Type_Info) -> bool {
    if ti.type == {
    case .BOOL;    return true;
    case .INTEGER; return true;
    case .STRING;  return true;
    case .FLOAT;   return true;
    case .ENUM;    return true;
    case .VARIANT; return is_valid_parameter_type(ti.(*Type_Info_Variant).variant_of);
    case .POINTER; return is_valid_parameter_type(ti.(*Type_Info_Pointer).pointer_to);
    case;          return ti == xx type_info([]u8); // blob
    }
}

query_column_types_are_compatible :: (given: *Type_Info, needed: Type) -> bool {
    if     given.type == .VARIANT
    return query_column_types_are_compatible(given.(*Type_Info_Variant).variant_of, needed);
    
    if needed == {
    case s64;     return given.type == .INTEGER || given.type == .ENUM || given.type == .BOOL;
    case float64; return given.type == .FLOAT;
    case string;  return given.type == .STRING;
    case []u8;    return given == type_info([]u8);
    case void;    return true; // column could not be typed so fall back on SQLite's type conversion magic
    case;
        assert(false, "Needed type % is not a sqlite column type. See map_sqlite_type() for valid types", needed);
        return false;
    }
}

bind_parameter :: (stmt: *sqlite3_stmt, index: s32, parameter: $T) -> bool {
    status: s32;
    #if type_info(T).type == {
    case .INTEGER; {
        #if T == u64 {
            if parameter > Math.S64_MAX.(u64) {
                log_error("Failed to bind sql parameter % to index % because sqlite only supports s64, but the provided parameter is u64 with a value larger than S64_MAX", parameter, index);
                return false;
            }
        }
        status = sqlite3_bind_int64(stmt, index, parameter.(s64));
    }
    case .STRING; {
        if parameter.count < 0 {
            log_error("Failed to bind sql parameter to index % because string count was negative and sqlite3_bind_text64 only accepts unsigned integers", index);
            return false;
        }
        status = sqlite3_bind_text64(stmt, index,
            ifx parameter.count then parameter.data else xx *index, // Bind text_will bind_null if .data is null, so if the string is empty we give it a valid data but keep count zero
            parameter.count.(u64),
            null, SQLITE_UTF8 // is this a reasonable assumption?
        );
    }
    case .FLOAT; status = sqlite3_bind_double(stmt, index, parameter);
    case .VARIANT; return bind_parameter(stmt, index, parameter.(#run(*type_info(T).variant_of).(*Type).*));
    case .POINTER; if parameter then return bind_parameter(stmt, index, parameter.*); else status = sqlite3_bind_null(stmt, index);
    case .BOOL; {
        status = sqlite3_bind_int(stmt, index, xx parameter);
    }
    case; #if T == {
        case []u8; {
            if parameter.count < 0 {
                log_error("Failed to bind sql parameter to index % because blob count was negative and sqlite3_bind_blob64 only accepts unsigned integers", index);
                return false;
            }
            status = sqlite3_bind_blob64(stmt, index,
                ifx parameter.count then parameter.data else xx *index, // Bind text_will bind_null if .data is null, so if the string is empty we give it a valid data but keep count zero
                parameter.count.(u64), null
            );
        }
        case; #run Compiler.compiler_report(tprint("TODO: unsupported parameter type %", T));
    }
    }
    
    if status != SQLITE_OK {
        log_error("Could not bind parameter at index % of type %: %", index, T, get_sqlite_error(stmt));
        return false;
    }
    
    return true;
}

extract_column :: inline (stmt: *sqlite3_stmt, index: s32, column: *$T) -> bool {
    #if type_info(T).type == {
    case .VARIANT; return extract_column(stmt, index, column.(*#run(*type_info(T).variant_of).(*Type).*));
    case .BOOL; {
        column.* = sqlite3_column_int64(stmt, index).(T);
        return true;
    }
    case .ENUM; {
        internal :: #run Compiler.get_type(type_info(T).internal_type);
        return extract_column(stmt, index, column.(*internal));
    }
    case .INTEGER; {
        #if T == s64 {
            column.* = sqlite3_column_int64(stmt, index).(T);
        } else {
            #if T == {
            case u8;   MIN :: 0;                  MAX :: Math.U8_MAX.(s64);
            case s8;   MIN :: Math.S8_MIN.(s64);  MAX :: Math.S8_MAX.(s64);
            case u16;  MIN :: 0;                  MAX :: Math.U16_MAX.(s64);
            case s16;  MIN :: Math.S16_MIN.(s64); MAX :: Math.S16_MAX.(s64);
            case u32;  MIN :: 0;                  MAX :: Math.U32_MAX.(s64);
            case s32;  MIN :: Math.S32_MIN.(s64); MAX :: Math.S32_MAX.(s64);
            case u64;  MIN :: 0;                  MAX :: Math.S64_MAX.(s64); // use s64 max since sqlite does not actually support u64
            case; #run Compiler.compiler_report(tprint("TODO: unsupported column type %", T));
            }
            full_sized := sqlite3_column_int64(stmt, index);
            if full_sized < MIN || full_sized > MAX {
                log_error(
                    "Cannot extract s64 column (at index %) into % without overflow. The value was %.",
                     index, T, full_sized
                 );
                return false;
            }
            column.* = full_sized.(T);
        }
        return true;
    }
    case .FLOAT; {
        #if T == float64 {
            column.* = sqlite3_column_double(stmt, index).(T);
        } else {
            full_sized := sqlite3_column_double(stmt, index);
            if full_sized < Math.FLOAT32_MIN.(float64) || full_sized > Math.FLOAT32_MAX.(float64) {
                log_error(
                    "Cannot extract float64 column (at index %) without overflow. The value was %.",
                    index, full_sized
                );
                return false;
            }
            column.* = full_sized.(float32);
        }
        return true;
    }
    case .STRING; {
        column.* = copy_string({sqlite3_column_bytes(stmt, index).(s64), sqlite3_column_text(stmt, index)});
        return true;
    }
    case; #if T == {
        case []u8; {
            column.* = array_copy(([]u8).{sqlite3_column_bytes(stmt, index).(s64), sqlite3_column_text(stmt, index)});
            return true;
        }
        case void; return true; // this is in the case of a generated null column so there is nothing to extract!
        case; #run Compiler.compiler_report(tprint("TODO: unsupported column type  %", T));
    }
    }
}

// This procudure generates:
// SQLite_Context structure that stores all specified databse connecions and procedures
// SQLite_Types   structure that contains generated row types based on the Database_Schema.init
// strongly typed procedures for all Database_Schema.procedures

// Usage:
// #insert #run generate_schema_bindings(Generator_Options.{...}, Database_Schema.{...}, Database_Schema.{...}, ...);
generate_schema_bindings :: (
    using options: Generator_Options,
    dbs: ..Database_Schema,
    loc := #caller_location
) -> string #compile_time {
    SQLITE_CONTEXT :: #string _JAI
SQLite_Context :: struct {
    connections : SQLite_Connections;
    procedures  : SQLite_Procedures;
}
    _JAI;
    
    using Compiler;
    
    if !dbs compiler_report(
        "Cannot generate anything if you do not provide any databases!",
        loc=loc
    );
    
    // we muck around with the print style so we better reset it!
    ps := context.print_style;
    defer context.print_style = ps;
    
    {
        using context.print_style;
        default_format_struct.use_long_form_if_more_than_this_many_members = Math.S64_MAX;
        default_format_array.stop_printing_after_this_many_elements = -1;
    }
    
    // this is kinda dumb, but I want to make sure that the columns are valid jai identifiers
    // so I will use the jai lexer module to verify....
    JL :: #import "Jai_Lexer";
    lx :  JL.Lexer;
    not_a_valid_identifier :: (str: string) -> bool #expand {
        lx.input               = str;
        lx.input_cursor        = 0;
        lx.token_array_cursor  = 0;
        lx.num_incoming_tokens = 0;
        return JL.peek_token(*lx, 0).type != .IDENT || JL.peek_token(*lx, 1).type != .END_OF_INPUT;
    }
    
    prepare :: (db: *sqlite3, repr: *u8, $do_assert := true, loc:=#caller_location) -> *sqlite3_stmt #expand {
        stmt: *sqlite3_stmt;
        status := sqlite3_prepare_v2(db, repr, -1, *stmt, null);
        
        #if do_assert
        then assert(status == SQLITE_OK, get_sqlite_error(db), loc=loc);
        else if status != SQLITE_OK then return null;
        
        `defer {
            status := sqlite3_finalize(stmt);
            assert(status == SQLITE_OK, get_sqlite_error(db), loc=loc);
        }
        return stmt;
    }
    
    sb: String_Builder;
    remember_allocators(*sb);
    P :: (s: string) #expand { append(*sb, s); }
    P :: (fmt: string, args: ..Any) #expand { print(*sb, fmt, ..args); }
    
    push_allocator(temp);
    auto_release_temp();
    procedures: [..]struct {
        db: string;
        name: string;
        index: int; // index into Database_Schema.procedures
        db_index: int; // index into dbs
        arguments: []*Code_Declaration;
        return_array_element_type: *Code_Node; // can be null if query just modifies without getting rows
        is_aggregate: bool; // always returns a single column so the return type does not need to be an array
        column_types: []Type;
        column_names: []string;
    };
    
    P("SQLite_Types :: struct {\n");
    for def, def_index: dbs {
        P("    % :: struct {\n", def.name);
        defer P("    };\n");
        
        if !def.path compiler_report("TODO: error about def.path", loc=loc);
        if !def.name compiler_report("TODO: error about def.name", loc=loc);
        
        db: *sqlite3;
        status := sqlite3_open(":memory:", *db);
        assert(status == SQLITE_OK);
        if def.init {
            err: *u8;
            status = sqlite3_exec(db, def.init.data, null, null, *err);
            if status != SQLITE_OK compiler_report(
                tprint(
                    "Error in initialization script for database %: %\nLine of error:\n%",
                    def.name, to_string(err), get_sqlite_error_line(db, def.init)
                ),
                loc=loc
            );
        } else {
            disk_db: *sqlite3;
            status := sqlite3_open_v2(String.join(compile_time_db_path, def.path, "\0").data, *disk_db, SQLITE_OPEN_READONLY, null);
            assert(status == SQLITE_OK);
            
            // we want to copy the schema of the on disk db into the in memory db so that
            // we can do the query analysis stuff to generate without potentially affecting
            // the real database.
            stmt := prepare(disk_db, "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY type DESC");
            while sqlite3_step(stmt) == SQLITE_ROW {
                sql := sqlite3_column_text(stmt, 0);
                status := sqlite3_exec(db, sql, null, null, null);
                assert(status == SQLITE_OK);
            }
        }
        
        defer sqlite3_close(db);
        
        get_tables_stmt := prepare(db, "SELECT name FROM sqlite_master WHERE type='table';");
        while sqlite3_step(get_tables_stmt) != SQLITE_DONE {
            table_name: string = ---;
            table_name.data  = sqlite3_column_text(get_tables_stmt, 0);
            table_name.count = xx sqlite3_column_bytes(get_tables_stmt, 0);
            
            // do not add metadata tables
            if table_name == "sqlite_sequence" continue;
            
            P("        % :: struct {\n", table_name);
            defer P("        };\n");
            
            // we clear all data from tables so that we can differentiate aggregate procedures from row yielding ones
            status := sqlite3_exec(db, tprint("DELETE FROM %;\0", table_name).data, null, null, null);
            assert(status == SQLITE_OK);
            
            fks: [..] struct{ from_col: string; to_col: string; table: string; };
            fks.allocator = temp;
            fk_stmt := prepare(db, tprint("PRAGMA foreign_key_list(%);\0", table_name).data);
            while sqlite3_step(fk_stmt) == SQLITE_ROW {
                from_col: string = ---;
                from_col.data  = sqlite3_column_text(fk_stmt, 3);
                from_col.count = xx sqlite3_column_bytes(fk_stmt, 3);
                
                to_table: string = ---;
                to_table.data  = sqlite3_column_text(fk_stmt, 2);
                to_table.count = xx sqlite3_column_bytes(fk_stmt, 2);
                
                to_col: string = ---;
                to_col.data  = sqlite3_column_text(fk_stmt, 4);
                to_col.count = xx sqlite3_column_bytes(fk_stmt, 4);
                
                array_add(*fks, {copy_string(from_col), copy_string(to_col), copy_string(to_table)});
            }
            
            pragma_stmt := prepare(db, tprint("PRAGMA table_info(%);\0", table_name).data);
            while sqlite3_step(pragma_stmt) == SQLITE_ROW {
                cid := sqlite3_column_int(pragma_stmt, 0);
                
                col_name: string = ---;
                col_name.data  = sqlite3_column_text(pragma_stmt, 1);
                col_name.count = xx sqlite3_column_bytes(pragma_stmt, 1);
                
                // This should never fire because I cannot think of a case where something is a valid sqlite ident,
                // but not a jai one......
                if not_a_valid_identifier(col_name) compiler_report(
                    tprint(
                        "Column % of table % of schema % is not a valid Jai identifier and can therefore not be used to generate a struct member of that name!", col_name, table_name, def.name
                    ), loc=loc
                );
                
                col_type: string = ---;
                col_type.data  = sqlite3_column_text(pragma_stmt, 2);
                col_type.count = xx sqlite3_column_bytes(pragma_stmt, 2);
                
                not_null    := sqlite3_column_int(pragma_stmt, 3);
                
                column_kind: enum {
                    NORMAL;
                    PRIMARY_KEY;
                    FOREIGN_KEY;
                };
                fk: type_of(fks.data.*);
                
                if sqlite3_column_int(pragma_stmt, 5) {
                    column_kind = .PRIMARY_KEY;
                } else {
                    for fks if col_name == it.from_col {
                        column_kind = .FOREIGN_KEY;
                        fk = it;
                        break;
                    }
                }
                
                col_type = String.to_upper_copy(col_type);
                got_type, type := map_sqlite_type(col_type);
                if !got_type compiler_report(tprint(
                    "TODO: unsupported type `%` for column `%`",
                    col_type, col_name,
                ));
                
                if #complete column_kind == {
                case .NORMAL;      P("            %: %;\n", col_name, type);
                case .PRIMARY_KEY; P("            %: #type,distinct %;\n", col_name, type);
                case .FOREIGN_KEY; P("            %: type_of(SQLite_Types.%.%.%);\n", col_name, def.name, fk.table, fk.to_col);
                }
            }
        }
                
        for def.procedures {
            node := compiler_get_nodes(it.header);
            if !node then compiler_report(
                tprint(
                    "Could not get header for query at index % of db %. Make sure to provide both a header an the query itself!",
                    it_index, def.name,
                ),
                loc=loc
            );
            
            if   node.kind != .DECLARATION
            then compiler_report("TODO: actual error message");
            
            decl := node.(*Code_Declaration);
            if !(decl.flags & .IS_CONSTANT)
            then compiler_report("TODO: actual error message");
            
            head := decl.expression.(*Code_Procedure_Header);
            if head.kind != .PROCEDURE_HEADER
            then compiler_report("TODO: actual error message");
            
            q := array_add(*procedures);
            q.db        = def.name;
            q.name      = decl.name;
            q.index     = it_index;
            q.db_index  = def_index;
            q.arguments = head.arguments;
            
            stmt := prepare(db, temp_c_string(it.query), do_assert=false);
            if !stmt compiler_report(
                tprint("Could not parse SQL (%)", get_sqlite_error(db)),
                loc=make_location(decl)
            );
            
            params := sqlite3_bind_parameter_count(stmt);
            if params != q.arguments.count then compiler_report(
                tprint(
                    "Mismatched number of query arguments. SQL expects %, while header expects %",
                    params, q.arguments.count
                ), loc=make_location(decl)
            );
            
            cols_count := sqlite3_column_count(stmt);
            
            if cols_count {
                if head.returns.count != 1 compiler_report(
                    "The header of a query that returns rows must have exactly one return type that specifies the return type. Do `[]Row_Type` for procedures that can return many or no rows or just `Row_Type` if you expcect only a single row.",
                    loc=make_location(head)
                );
                
                q.return_array_element_type = head.returns[0].type_inst.type_valued_expression;
                q.is_aggregate = xx q.return_array_element_type;
                if !q.return_array_element_type {
                    if !head.returns[0].type_inst.array_element_type compiler_report(
                        "Unsupported row type. Only simple types (int, float, string, []u8) and structs composed of simple types are allowed.", loc=make_location(head.returns[0].type_inst),
                    );
                    q.return_array_element_type = head.returns[0].type_inst.array_element_type;
                }
                
                q.column_types = NewArray(cols_count, type_of(q.column_types.data.*));
                for *q.column_types {
                    col_type := String.to_upper_copy(to_string(sqlite3_column_decltype(stmt, xx it_index)));
                    got_type, type := map_sqlite_type(col_type);
                    if !got_type compiler_report(tprint(
                        "internal error: Unsupported type `%` for column % of query % of db %.",
                        col_type, it_index, q.name, q.db
                    ));
                    it.* = type;
                }
                
                // we only do name checking stuff when we return multiple columns, because those get extracted into
                // structs and the names of thhe members of that struct need to match the column names. In the case
                // of a query returning a single column we just typecheck the column to the return value directly
                if cols_count > 1 {
                    q.column_names = NewArray(cols_count, type_of(q.column_names.data.*));
                    for *q.column_names {
                        c_string := sqlite3_column_name(stmt, xx it_index);
                        assert(xx c_string);
                        column_name := to_string(c_string);
                        
                        if   not_a_valid_identifier(column_name)
                        then compiler_report(
                            tprint(
                                "Column `%` returned by query `%` is not a valid Jai identifier and can therefore not be bound to a struct member of the expected return type! You can do `% AS x` to alias the column to a valid identifier.",
                                column_name, q.name, column_name
                            ), loc=make_location(decl)
                        );
                        
                        it.* = copy_string(column_name);
                    }
                }
                
                // So we bind the number 1 to all parameters here. 
                // We do this because I have found that if you do not 
                // bind a paramter that goes after a limit statment you will
                // get a SQLITE_MISMATCH when stepping. The reason we do 1 instead of 0
                // is that 1 will still return a row (with NULL columns) if it is an aggregate,
                // but will return no rows if it is an aggregate that uses group by. We want this
                // since group by will return zero or more rows while an aggregate without group by
                // will always return a single row even if it has a specified limit (unless that limit is zero
                // in which case it will not return anything, hence the 1).
                if params for 1..params {
                    status := sqlite3_bind_int(stmt, xx it, 1);
                    assert(status == SQLITE_OK);
                }
                
                step_status := sqlite3_step(stmt);
                if step_status == {
                case SQLITE_DONE;
                case SQLITE_ROW; if !q.is_aggregate compiler_report(
                    "Query header has an array return type, but we were able to deduce that the sql is an aggregate query. Change the return type to be a row type instead of an array type to fix this error.",
                loc=make_location(head));
                case; compiler_report(tprint("internal error: Unexpected step status % in %.%: %\n%", step_status, def.name, q.name, get_sqlite_error(db), it.query));
                }
            } else {
                if head.returns.count != 0 compiler_report(
                    "The header of a query that does not return rows cannot have any return values.",
                    loc=make_location(head)
                );
            }
        }
    }
    P("}\n\n");
    
    escape_string :: (s: string) #expand {
        append(*sb, "\"");
        for 0..s.count-1 {
            c := s[it];
            if c == {
            case 9;    append(*sb, "\\t" .data, 2);
            case 10;   append(*sb, "\\n" .data, 2);
            case 13;   append(*sb, "\\r" .data, 2);
            case 34;   append(*sb, "\\\"".data, 2);
            case 92;   append(*sb, "\\\\".data, 2);
            case 0x1f; append(*sb, "\\%" .data, 2);
            case;      append(*sb, *c, 1);
            }
        }
        append(*sb, "\"");
    }
    
    P("SQLite_Connections :: struct {\n");
    for dbs {
        P("    % := ", it.name);
        if sqlite_module P("%.", sqlite_module);
        P("Database.{path="); escape_string(it.path);
        P(", init=");         escape_string(it.init);
        P("};\n");
    }
    P("}\n\n");
    
    P("SQLite_Procedures :: struct {\n");
    for procedures {
        P("    % := ", it.name);
        if sqlite_module P("%.", sqlite_module);
        P("Statement.{repr=", it.name, sqlite_module);
        print_item_to_builder(*sb, dbs[it.db_index].procedures[it.index].query, inside_struct_or_array=true);
        P("};\n");
    }
    P("}\n\n");
    
    P(SQLITE_CONTEXT);
    P("\n");
    
    for procedures {
        P("% :: (__sqlite: *SQLite_Context", it.name);
        for it.arguments {
            P(", ");
            Program_Print.print_expression(*sb, it);
        }
        
        P(") -> (");
        if sqlite_module P("%.", sqlite_module);
        P("Result");
        
        if it.return_array_element_type {
            P(", %", ifx !it.is_aggregate then "[]");
            Program_Print.print_expression(*sb, it.return_array_element_type);
        }
        P(") {\n");
        defer P("}\n\n");
        
        if sqlite_module   P("    using,only(execute_statement) %;\n", sqlite_module);
        if compiler_module P("    using,only(get_type) %;\n", compiler_module);
        if basic_module    P("    using,only(log_error, array_add) %;\n", basic_module); 
        
        if it.return_array_element_type {
            P("    __this   :: type_of(#this);\n");
            P("    __rows   :  %1#run get_type(type_info(__this).return_types[1]%2);\n",
                ifx !it.is_aggregate then "[..]",
                ifx !it.is_aggregate then ".(*Type_Info_Array).element_type",
            );
        }
        
            // ifx it.return_array_element_type then (ifx it.is_aggregate then "VALUE" else "ROWS") else "UPDATE",
        P("    __status := execute_statement(*__sqlite.connections.%, *__sqlite.procedures.%,\n", it.db, it.name, );
        if  !it.arguments {
            P("        #code,null,\n");
        } else {
            P("        #code {\n");
            for arg: it.arguments {
                P("            if !bind_parameter(stmt, %, `%) return .ERROR;\n", it_index+1, arg.name);
            }
            P("        },\n");
        }
        
        if !it.return_array_element_type {
            // UPDATE;
            P("        #code,null,\n");
        } else {
            P("        #code {\n");
            if it.is_aggregate
            then P("            __row := *`__rows;\n");
            else P("            __row := array_add(*`__rows);\n");
            
            if  !it.column_names
            then P("            if !extract_column(stmt, 0, __row) return .ERROR;\n");
            else for it.column_names P("            if !extract_column(stmt, %, *__row.%) return .ERROR;\n", it_index, it);
            
            if it.is_aggregate P(#string _JAI
            step_status = sqlite3_step(stmt);
            if step_status != SQLITE_DONE {
                log_error("Aggregate query got unexpected status % after extracting a single row", step_status);
                return .ERROR;
            }
            return .OK;
            _JAI);
            
            P("        },\n");
        }
        
        P("    );\n");
        P("    return __status%;\n", ifx it.return_array_element_type then ", __rows");
    }
    
    
    locations: [..]Source_Code_Location;
    P("#run {\n    info: *Type_Info_Procedure;\n\n");
    if sqlite_module P("    using,only(typecheck_parameters, typecheck_columns) %;\n", sqlite_module);
    for procedures {
        if !it.arguments && !it.return_array_element_type continue;
        
        P("    info = type_info(type_of(%));\n", it.name);
        header := compiler_get_nodes(dbs[it.db_index].procedures[it.index].header)
            .(*Code_Declaration)
            .expression
            .(*Code_Procedure_Header);
            
        if it.arguments {
            array_reset_keeping_memory(*locations);
            for header.arguments array_add(*locations, make_location(it.type_inst));
            P("    typecheck_parameters({info.argument_types.count-1, info.argument_types.data+1}, .%);\n", locations);
        }
        
        if it.return_array_element_type {
            location := make_location(header.returns[header.returns.count-1].type_inst);
            P("    typecheck_columns(%, info.return_types[1]%, .%, .%);\n",
                location, ifx !it.is_aggregate then ".(*Type_Info_Array).element_type",
                it.column_types, it.column_names
            );
        }
        
        P("\n");
    }
    P("}\n\n");
    
    return builder_to_string(*sb);
}

typecheck_parameters :: (types: []*Type_Info, locations: []Source_Code_Location) #compile_time {
    for types if !is_valid_parameter_type(it) {
        Compiler.compiler_report(tprint(
            "Type % is not a valid query parameter type. See SQLite.is_valid_parameter_type() for valid parameter types",
            Compiler.get_type(it)
        ), loc=locations[it_index]);
    }
}

typecheck_columns :: (
    loc: Source_Code_Location,
    row_type: *Type_Info,
    column_types: []Type,
    column_names: []string
) #compile_time {
    report :: (fmt: string, args: ..Any) #expand { Compiler.compiler_report(tprint(fmt, ..args), loc=loc); }
    if column_types.count == 1 {
        if !query_column_types_are_compatible(row_type, column_types[0]) then report(
            "Type % is not compatible with expected column type %. See SQLite.is_valid_columnr_type() for valid column types",
            Compiler.get_type(row_type), column_types[0]
        );
    } else {
        tis := (*row_type).(**Type_Info_Struct).*;
        if tis.type != .STRUCT then report(
            "Type % is not a struct and therefore cannot be used to extract the % columns returned by this query",
            Compiler.get_type(row_type), column_types.count
        );
        
        for column_names {
            member := get_field(tis, it);
            if !member then report(
                "Column % does not map to any of the members of row type %",
                it, Compiler.get_type(row_type)
            );
            
            if !query_column_types_are_compatible(member.type, column_types[it_index]) then report(
                "Column % return from query of type % is not compatible with matching row type member of the same name (its type is %)",
                it, column_types[it_index], Compiler.get_type(member.type)
            );
        }
    }
}

#scope_file
#import "Basic";
String        :: #import "String";
Program_Print :: #import "Program_Print";
Compiler      :: #import "Compiler";
Math          :: #import "Math"; // for limits
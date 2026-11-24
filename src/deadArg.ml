(***************************************************************************)
(*                                                                         *)
(*   Copyright (c) 2014-2025 LexiFi SAS. All rights reserved.              *)
(*                                                                         *)
(*   This source code is licensed under the MIT License                    *)
(*   found in the LICENSE file at the root of this source tree             *)
(*                                                                         *)
(***************************************************************************)

open Types
open Typedtree

open DeadCommon

let increment_count label count_tbl =
  let count = Hashtbl.find_opt count_tbl label |> Option.value ~default:0 in
  let count = count + 1 in
  Hashtbl.replace count_tbl label count;
  count

let register_use label expr loc last_loc count_tbl =
  let use_kind =
    match expr.exp_desc with
    | Texp_construct (_, {cstr_name = "None"; _}, _) -> `Discard
    | _ -> `With_val
  in
  let count = increment_count label count_tbl in
  let oa_id = label, count - 1 in
  let use_loc =
    if expr.exp_loc.Location.loc_ghost then last_loc
    else expr.exp_loc.Location.loc_start
  in
  if check_underscore label then
    let state = State.get_current () in
    State.Opt_args.add_use ~fun_loc:loc ~oa_id ~use_loc ~use_kind state.opt_args
    |> ignore

let rec register_uses loc args =
  List.iter
    (fun (_, e) -> Option.iter register_higher_order_uses e)
    args;
  if is_ghost loc then () (* Ghostbuster *)
  else
    let count_tbl = Hashtbl.create 8 in
    let register_opt_arg_use = function
      | (Asttypes.Optional label, Some expr) ->
          register_use label expr loc !last_loc count_tbl
      | _ -> ()
    in
    List.iter register_opt_arg_use args

(* Verify the nature of the argument to detect and treat function applications and uses *)
and register_higher_order_uses e =
  (* Optional arguments expected by arrow-typed parameter are considered used
   * because they are necessary to match the expected signature *)
  let register_opt_args_uses loc typ =
    let rec get_labels labels typ =
      match get_deep_desc typ with
      | Tarrow (arg_label, _, t, _) ->
          let labels =
            match arg_label with
            | Asttypes.Optional label -> label :: labels
            | _ -> labels
          in
          get_labels labels t
      | _ -> labels
    in
    let labels = get_labels [] typ in
    let count_tbl = Hashtbl.create 8 in
    let register_opt_arg_use label =
      register_use label e loc !last_loc count_tbl
    in
    List.iter register_opt_arg_use labels
  in
  match e.exp_desc with
  | Texp_ident (_, _, {val_loc = {Location.loc_start = loc; _}; _}) ->
      register_opt_args_uses loc e.exp_type
  | Texp_apply (exp, _) -> (
      match exp.exp_desc with
      | Texp_ident (_, _, {val_loc = {Location.loc_start = loc; loc_ghost; _}; _})
      | Texp_field (_, _, {lbl_loc = {Location.loc_start = loc; loc_ghost; _}; _}) ->
          register_opt_args_uses loc e.exp_type;
          (* TODO: Why do we want to set last_loc here ? *)
          if not loc_ghost then last_loc := loc
      | _ -> ()
    )
  | Texp_let (_, [binding], expr) -> (
      (* Partial application as argument may be cut in two parts:
       * [let _ = binding in expr] with [expr] discarding opt args *)
      let ( let$ ) x f = Option.iter f x in
      let$ ident_loc =
        match binding.vb_expr.exp_desc with
        | Texp_apply ({exp_desc = Texp_ident (_, _, val_desc); _}, _)
        | Texp_ident (_, _, val_desc) ->
            Some val_desc.val_loc.loc_start
        | _ -> None
      in
      let$ (c_lhs, c_rhs) =
        match expr.exp_desc with
        #if OCAML_VERSION >= (5, 2, 0)
        | Texp_function (_, Tfunction_cases {cases = [case]; _}) ->
        #else
        | Texp_function {cases = [case]; _} ->
        #endif
            Some (case.c_lhs, case.c_rhs)
        | _ -> None
      in
      match (c_lhs.pat_desc, c_rhs.exp_desc) with
      | (Tpat_var _, Texp_apply (_, args)) ->
          if c_lhs.pat_loc.loc_ghost && c_rhs.exp_loc.loc_ghost
             && expr.exp_loc.loc_ghost
          then
            let args = Utils.Compat.options_of_args args in
            register_uses ident_loc args
      | _ -> ()
    )
  | _ -> ()

let rec bind loc expr =
  let state = State.get_current () in
  match expr.exp_desc with
  #if OCAML_VERSION >= (5, 2, 0)
  | Texp_function (params, body) -> bind_function loc params body
  #else
  | Texp_function {arg_label; cases; _} ->
      let expr_loc = expr.exp_loc.Location.loc_start in
      bind_function loc expr_loc arg_label cases
  | Texp_let (_, [_], in_expr) ->
      (* optional arguments with default value
         `fun ?(opt = default) x -> ...`
         are translated into
         ```
         fun ?opt ->
           (let opt = match opt with
             Some sth -> sth | None -> default
           in
           fun x -> ...
           )[@@#default]
         ```
         Checking if we have a `let ... in` with a "#default" attribute
         is enough to identify those cases.
        *)
      let is_default expr =
        List.exists
          (fun Parsetree.{attr_name={txt; _}; _} -> String.equal txt "#default")
          expr.exp_attributes
      in
      if is_default expr then bind loc in_expr
  #endif
  | exp_desc
    when Config.must_report_opt_args state.config
         && DeadType.nb_args ~keep:`Opt expr.exp_type > 0 ->
      let ( let$ ) x f = Option.iter f x in
      let$ loc2 =
        match exp_desc with
        | Texp_apply ({exp_desc = Texp_ident (_, _, {val_loc = loc; _}); _}, _)
        | Texp_apply ({exp_desc = Texp_field (_, _, {lbl_loc = loc; _}); _}, _)
        | Texp_ident (_, _, {val_loc = loc; _}) ->
            Some loc.loc_start
        | _ -> None
      in
      State.Opt_args.add_alias ~alias_loc:loc ~orig_loc:loc2 state.opt_args
      |> ignore
  | _ -> ()

and register_optional_param state loc = function
  | Asttypes.Optional oa_name
    when Config.must_report_opt_args state.State.config ->
      let builddir = State.File_infos.get_builddir state.file_infos in
      State.Opt_args.add_exported_declaration ~builddir ~fun_loc:loc ~oa_name state.opt_args
      |> ignore
  | _ -> ()

and arg_type arg_label pat_type =
  match arg_label with
  | Asttypes.Optional _ ->
      (* The type of optional arguments is wrapped in option *)
      begin match get_deep_desc pat_type with
      | Tconstr (_, [typ], _) -> typ
      | _ -> pat_type
      end
  | _ -> pat_type

#if OCAML_VERSION >= (5, 2, 0)
and bind_function loc params body =
  let state = State.get_current () in
  let process_params params =
    let check_param_style arg_loc arg_label = function
      | Tparam_pat {pat_type; _}
      | Tparam_optional_default ({pat_type; _}, _) ->
          let arg_type = arg_type arg_label pat_type in
          DeadType.check_style arg_type arg_loc.Location.loc_start
    in
    List.iter
      (fun {fp_kind; fp_arg_label; fp_loc; _} ->
        check_param_style fp_loc fp_arg_label fp_kind;
        register_optional_param state loc fp_arg_label
      )
      params
  in
  let process_body = function
    | Tfunction_body exp
    | Tfunction_cases {cases = [{c_rhs = exp; _}]; _} ->
        bind loc exp
    | _ -> ()
  in
  process_params params;
  process_body body
#elif OCAML_VERSION >= (4, 14, 0) && OCAML_VERSION < (5, 2, 0)
and bind_function loc expr_loc arg_label cases =
  let state = State.get_current () in
    match cases with
    | {c_lhs = {pat_type; _}; c_rhs; _}::[] ->
        let arg_type = arg_type arg_label pat_type in
        DeadType.check_style arg_type expr_loc;
        register_optional_param state loc arg_label;
        bind loc c_rhs
    | _ -> ()
#else
#error "unsupported version"
#endif

                (********   WRAPPING  ********)

let wrap f x y =
  let state = State.get_current () in
  if Config.must_report_opt_args state.config then
    f x y
  else ()

let register_uses val_loc args = wrap register_uses val_loc args

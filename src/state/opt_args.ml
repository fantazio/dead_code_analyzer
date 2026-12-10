type use_kind = [ `With_val | `Discard ]

let equal_use_kind uk1 uk2 =
  match uk1, uk2 with
  | `With_val, `With_val
  | `Discard, `Discard -> true
  | _ -> false

module UseKindHash =
  Hashtbl.Make(struct
    type t = use_kind
    let equal = equal_use_kind
    let hash = Hashtbl.hash
  end)

type opt_arg_id = string * int

type t = {
  declarations : int Utils.StringHash.t Utils.StringHash.t Utils.LocHash.t;
    (** fun_loc -> builddir -> oa_name -> count *)
  uses : Utils.LocSet.t UseKindHash.t Utils.IntHash.t Utils.StringHash.t Utils.LocHash.t;
    (** fun_loc -> oa_name -> oa_occur -> use_kind -> use_locs *)
  aliases : Utils.LocSet.t Utils.LocHash.t
    (** alias_loc -> orig_locs
        NOTE: an alias is a binding from [alias_loc] to partially applied
              [orig_loc]. A location may be an alias to multiple locations
              e.g. in the case of branching.
    *)
}

let create () =
  let open Utils in
  let declarations = LocHash.create 128 in
  let uses = LocHash.create 128 in
  let aliases = LocHash.create 128 in
  {declarations; uses; aliases}

(* Repeated function for each tbl types. Can probably be improved via
   1st class modules.
*)
let lochash_find_or_default tbl key ~default =
  let open Utils in
  match LocHash.find_opt tbl key with
  | Some res -> res
  | None ->
      let res = default () in
      LocHash.add tbl key res;
      res

let stringhash_find_or_default tbl key ~default =
  let open Utils in
  match StringHash.find_opt tbl key with
  | Some res -> res
  | None ->
      let res = default () in
      StringHash.add tbl key res;
      res

let inthash_find_or_default tbl key ~default =
  let open Utils in
  match IntHash.find_opt tbl key with
  | Some res -> res
  | None ->
      let res = default () in
      IntHash.add tbl key res;
      res

let usekindhash_find_or_default tbl key ~default =
  match UseKindHash.find_opt tbl key with
  | Some res -> res
  | None ->
      let res = default () in
      UseKindHash.add tbl key res;
      res

let get_or_create_oa_tbl ~builddir ~fun_loc opt_args =
  let open Utils in
  let builddir_tbl =
    let default () = StringHash.create 2 in
    lochash_find_or_default ~default opt_args.declarations fun_loc
  in
  let oa_tbl =
    let default () = StringHash.create 4 in
    stringhash_find_or_default ~default builddir_tbl builddir
  in
  oa_tbl, opt_args

let add_exported_declaration ~builddir ~fun_loc ~oa_name opt_args =
  let open Utils in
  let oa_tbl, opt_args = get_or_create_oa_tbl ~builddir ~fun_loc opt_args in
  let count =
    let default () = 0 in
    stringhash_find_or_default ~default oa_tbl oa_name
  in
  StringHash.replace oa_tbl oa_name (count + 1);
  opt_args

let add_function_declaration ~builddir ~fun_loc opt_args =
  let _oa_tbl, opt_args = get_or_create_oa_tbl ~builddir ~fun_loc opt_args in
  opt_args

let remove_exported_declaration ?builddir ~fun_loc ~oa_name ?(all = true) opt_args =
  let open Utils in
  begin (* actual removal *)
  match LocHash.find_opt opt_args.declarations fun_loc with
  | None -> ()
  | Some builddir_tbl ->
      let remove builddir oa_tbl =
        begin (* remove from oa_tbl *)
        if all then StringHash.remove oa_tbl oa_name
        else
          match StringHash.find_opt oa_tbl oa_name with
          | None -> ()
          | Some 1 -> StringHash.remove oa_tbl oa_name
          | Some count -> StringHash.replace oa_tbl oa_name (count - 1)
        end;
        if StringHash.length oa_tbl = 0 then
          StringHash.remove builddir_tbl builddir
      in
      begin (* remove from builddir *)
      match builddir with
      | None -> StringHash.iter remove builddir_tbl
      | Some builddir ->
          match StringHash.find_opt builddir_tbl builddir with
          | None -> ()
          | Some oa_tbl -> remove builddir oa_tbl
      end;
      if StringHash.length builddir_tbl = 0 then
        LocHash.remove opt_args.declarations fun_loc
  end;
  opt_args

let remove_exported_declarations ?builddir ~fun_loc opt_args =
  let open Utils in
  begin (* actual removal *)
  match builddir with
  | None -> LocHash.remove opt_args.declarations fun_loc
  | Some builddir ->
      match LocHash.find_opt opt_args.declarations fun_loc with
      | None -> ()
      | Some builddir_tbl ->
          StringHash.remove builddir_tbl builddir;
          if StringHash.length builddir_tbl = 0 then
            LocHash.remove opt_args.declarations fun_loc
  end;
  opt_args

let is_exported_declaration ~fun_loc opt_args =
  Utils.LocHash.mem opt_args.declarations fun_loc

let add_use ~fun_loc ~oa_id ~use_loc ~(use_kind: [< `With_val | `Discard ]) opt_args =
  let oa_name, oa_occur = oa_id in
  let open Utils in
  let names_tbl =
    let default () = StringHash.create 4 in
    lochash_find_or_default ~default opt_args.uses fun_loc
  in
  let occur_tbl =
    let default () = IntHash.create 2 in
    stringhash_find_or_default ~default names_tbl oa_name
  in
  let kind_tbl =
    let default () = UseKindHash.create 2 in
    inthash_find_or_default ~default occur_tbl oa_occur
  in
  let use_set =
    let default () = LocSet.empty in
    usekindhash_find_or_default ~default kind_tbl use_kind
  in
  let use_set = LocSet.add use_loc use_set in
  UseKindHash.replace kind_tbl use_kind use_set;
  opt_args

let remove_uses ~fun_loc ?oa_id opt_args =
  let open Utils in
  begin (* clear uses *)
    match oa_id with
    | None -> LocHash.remove opt_args.uses fun_loc
    | Some (oa_name, oa_occur) ->
        let ( let$ ) x f = Option.iter f x in
        let$ name_tbl = LocHash.find_opt opt_args.uses fun_loc in
        let$ occur_tbl = StringHash.find_opt name_tbl oa_name in
        IntHash.remove occur_tbl oa_occur;
        if IntHash.length occur_tbl = 0 then
          StringHash.remove name_tbl oa_name;
        if StringHash.length name_tbl = 0 then
          LocHash.remove opt_args.uses fun_loc
  end;
  opt_args

let get_uses ~fun_loc ~oa_id ~use_kind opt_args =
  let oa_name, oa_occur = oa_id in
  let open Utils in
  let ( let* ) x f = Option.bind x f in
  let ( let+ ) x f = Option.map f x in
  let kind_tbl =
    let* name_tbl = LocHash.find_opt opt_args.uses fun_loc in
    let* occur_tbl = StringHash.find_opt name_tbl oa_name in
    IntHash.find_opt occur_tbl oa_occur
  in
  let uses =
    let* kind_tbl in
    let+ uses = UseKindHash.find_opt kind_tbl use_kind in
    LocSet.elements uses
  in
  Option.value ~default:[] uses

let get_uses ~fun_loc ~oa_id ~(use_kind : [ `All | use_kind ]) opt_args =
  match use_kind with
  | `All ->
      let with_vals = get_uses ~fun_loc ~oa_id ~use_kind:`With_val opt_args in
      let discards = get_uses ~fun_loc ~oa_id ~use_kind:`Discard opt_args in
      discards @ with_vals
  | (`Discard | `With_val) as use_kind -> get_uses ~fun_loc ~oa_id ~(use_kind :> use_kind) opt_args

let get_used ~use_kind opt_args =
  let open Utils in
  let res = Hashtbl.create 128 in
  let iter_opt_arg fun_loc builddir oa_name oa_count =
    for oa_occur = 0 to oa_count - 1 do
      let oa_id = oa_name, oa_occur in
      let uses = get_uses ~fun_loc ~oa_id ~use_kind opt_args in
      let nb_uses = List.length uses in
      let used_n =
        match Hashtbl.find_opt res nb_uses with
        | Some used_n -> used_n
        | None -> []
      in
      let v = (fun_loc, oa_id, builddir) in
      Hashtbl.replace res nb_uses (v::used_n)
    done
  in
  let iter_opt_args fun_loc builddir oa_tbl =
    StringHash.iter (iter_opt_arg fun_loc builddir) oa_tbl
  in
  let iter_builddir fun_loc builddir_tbl =
    StringHash.iter (iter_opt_args fun_loc) builddir_tbl
  in
  LocHash.iter iter_builddir opt_args.declarations;
  res

let get_used_with_val opt_args =
  get_used ~use_kind:`With_val opt_args

let get_used_discard opt_args =
  get_used ~use_kind:`Discard opt_args

let add_alias ~orig_loc ~alias_loc opt_args =
  let open Utils in
  if orig_loc <> alias_loc then begin
    let orig_locs =
      let default () = LocSet.empty in
      lochash_find_or_default ~default opt_args.aliases alias_loc
    in
    let orig_locs = LocSet.add orig_loc orig_locs in
    LocHash.replace opt_args.aliases alias_loc orig_locs
  end;
  opt_args

let resolve_aliases opt_args =
  let open Utils in
  let ( let* ) x f = Option.bind x f in
  let find_origs ~fun_loc ~builddir ~oa_name ~oa_occur =
    let rec find_origs ~fun_loc ~oa_occur acc =
      let count =
        let* builddir_tbl = LocHash.find_opt opt_args.declarations fun_loc in
        let* oa_tbl = StringHash.find_opt builddir_tbl builddir in
        StringHash.find_opt oa_tbl oa_name
      in
      let count = Option.value ~default:0 count in
      if oa_occur < count then
        (* fun_loc explicitly declares oa_name *)
        (fun_loc, oa_occur)::acc
      else match LocHash.find_opt opt_args.aliases fun_loc with
      | None -> (fun_loc, oa_occur)::acc (* cannot go any further *)
      | Some orig_locs ->
          (* the opt arg belong to a partially applied function *)
          let oa_occur = oa_occur - count in
          LocSet.fold
            (fun fun_loc acc -> find_origs ~fun_loc ~oa_occur acc)
            orig_locs
            acc
    in
    find_origs ~fun_loc ~oa_occur []
  in
  let copy_uses ~orig ~oa_name kind_tbl =
    let orig_loc, orig_occur = orig in
    let copy_uses ~use_kind opt_args =
      let uses =
        match UseKindHash.find_opt kind_tbl use_kind with
        | None -> LocSet.empty
        | Some uses -> uses
      in
      let add_use use_loc opt_args =
        let oa_id = (oa_name, orig_occur) in
        add_use ~fun_loc:orig_loc ~oa_id ~use_loc ~use_kind opt_args
      in
      LocSet.fold add_use uses opt_args
    in
    copy_uses ~use_kind:`With_val opt_args
    |> copy_uses ~use_kind:`Discard
    |> ignore
  in
  let move_uses ~fun_loc ~oa_name ~oa_occur kind_tbl =
    LocHash.find_opt opt_args.declarations fun_loc
    |> Option.iter (StringHash.iter (fun builddir _oa_tbl ->
        find_origs ~fun_loc ~builddir ~oa_name ~oa_occur
        |> List.filter (fun orig -> orig <> (fun_loc, oa_occur))
        |> List.iter (fun orig -> copy_uses ~orig ~oa_name kind_tbl)
      ))
  in
  LocHash.iter
    (fun alias_loc _orig_loc ->
      match LocHash.find_opt opt_args.uses alias_loc with
      | None -> ()
      | Some name_tbl ->
          StringHash.iter
            (fun oa_name occur_tbl ->
              IntHash.iter
                (fun oa_occur kind_tbl ->
                  move_uses ~fun_loc:alias_loc ~oa_name ~oa_occur kind_tbl
                )
                occur_tbl
            )
            name_tbl
    )
    opt_args.aliases;
  opt_args

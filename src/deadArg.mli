(***************************************************************************)
(*                                                                         *)
(*   Copyright (c) 2014-2025 LexiFi SAS. All rights reserved.              *)
(*                                                                         *)
(*   This source code is licensed under the MIT License                    *)
(*   found in the LICENSE file at the root of this source tree             *)
(*                                                                         *)
(***************************************************************************)

open Typedtree

val collect_export : Location.t -> core_type -> unit
(** [collect_export fun_loc t] stores the optional arguments declared by [t]
    with [t] the type of the function declared at [fun_loc].
*)

val collect_export_from_type_decl: Typedtree.type_declaration -> unit
(** [collect_export_from_type_decl td] applies [collect_export] for each
    constructor and fields in [td].
*)

val register_uses :
  Lexing.position -> (Asttypes.arg_label * expression option) list -> unit
(** An optional argument is used if it is required match a signature, or if it
    is part of an application (w/ or w/o value) *)

val bind : Lexing.position -> Typedtree.expression -> unit
(** Bind the opt parameters of expr to the given position *)

val bind_scrutinee : 'k. Typedtree.expression -> 'k Typedtree.case -> unit
(** Bind the opt parameters of expr to the given position *)

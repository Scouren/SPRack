# The .spgrammar reference

One `.spgrammar` file describes one dialect: how its text is cut into
tokens, the form of each statement, and what the dialect means where its
syntax does not say. The reader and the writer for the dialect are both
generated from it. [Adding a simulator](adding-a-simulator.md) builds a file
step by step; this page lists every directive.

A grammar file is a list of directives. `#` starts a comment. The first
directive is `dialect <name>`, the name the dialect is known by. Kinds and
slots are the canonical vocabulary in `src/core/schema.zig`, which `sprack info`
prints; naming anything else is a compile error with the file and line.

## lexer

How the text is cut into lines, words and numbers. Each line is optional.

```text
lexer
  case      insensitive            # or: sensitive
  title     yes                    # first line is a title; optional prefix: yes "// "
  comment   line "*"               # whole-line comments
  comment   tail "$" ";"           # trailing comments
  comment   block "/*" "*/"
  annotation "*@"                  # a line that starts with this mark is an
                                   # annotation, a line for a tool that reads
                                   # the netlist (cktImg's `*@ order m1 m2`):
                                   # kept whole in its scope, written with the
                                   # target's mark (a comment where it has none)
  continue  lead "+"               # continuation marker at the start of the next line
  continue  trail "\"              # or at the end of this one
  parens    space                  # ( ) , are blanks; or: token
  expr      "{" "}"                # expression delimiters, may repeat
  expr      bare                   # expressions need no delimiters (Spectre)
  expr      after-equals           # undelimited after "=" up to the next blank
  quotes    '"' expr-in-values except rlgcfile   # "..." in a value slot is an
                                   # expression, in a path or name slot a string;
                                   # or: quotes '"' string (the default)
  values    strict                 # or: idents (a bare name may be a value)
  scale     meg=6 k=3 m=-3 u=-6    # suffix = power of ten; longest match wins
  readscale _=0 %=-2               # accepted when reading, never written
  oddscale  mil=25.4e-6            # multipliers that are not powers of ten
  units     ignore                 # letters after a number; or: after-scale
  numbers   strict                 # a malformed number (3.3.0) is refused
  vectors   comma                  # `[a, b]` written with commas; or: space
  end       ".end"
end
```

## Statements

One directive per form a statement can take. `rule` is read and written,
`read` and `write` one way only; a `block` is a statement that holds others.

```text
rule  tran = ".tran" step stop [ start [maxstep] ] [ skip_dc:"uic"=yes ]
write bjt[hicum2] = ...            # only for an instance whose model is of that family
read  include = ".inc" path        # this form is only read
write save = ".probe" signals+     # this form is only written

define wave = ( wave:"pulse" ... | wave:"pwl" ~"(" pwl+ ~")" )
rule  vsource = name~"V" pos neg [ <wave> ]   # a define, used by name

block subckt
  open   ".subckt" name ports* ( {...params} | "params:" {...params} )
  inner  "parameters" {...params}  # lines inside that belong to the header
  close  ".ends" [name]
end
block libsection
  open   ".lib" name
  close  ".endl" [name]
  closed                           # the opening line opens the block only where a
end                                # line starting with the closing word follows it
                                   # in the file; elsewhere the rules read it

header   ... end                   # lines at the top of every file
header folded ... end              # instead, when the source folds case
preamble ... end                   # lines at the top of the top netlist only
preamble unless global ... end     # unless a statement of that kind says it
needs resistor ... end             # lines written once if the kind is used
once verilog master ... end        # lines written after the last statement, once
                                   # for each value of the slot among the
                                   # statements of the kind written, sorted by
                                   # it: `{x}` is slot x of the first of them,
                                   # `{x.stem}` the file it names without
                                   # directory or suffix, `{x|y}` the first
                                   # that has a value (`.model {master}
                                   # d_cosim simulation="{file.stem|module}.vvp"`);
                                   # a place none fills is an error naming
                                   # the statement, and the line is not written.
                                   # Several `once` sections: in their order
modules ... end                    # the netlist written as modules that
                                   # instantiate each other by named ports
                                   # (structural Verilog); see below
names                              # what a name of an instance, a net, a
  ident    "A-Za-z_" "A-Za-z0-9_$" # subcircuit or a model may hold: its
  escape   whole "\" " "           # first characters and the rest (ranges
  keywords always and assign ...   # and characters), and the words it may
end                                # not be. Any other is escaped: `whole`
                                   # between the two marks (Verilog's
                                   # `\input `), `each` with the mark before
                                   # every character outside them (Spectre's
                                   # `B\[0\]`), a mark the reader drops
wrap "control" "endc" : op dc tran # these kinds are collected into one block
raw ".control" ".endc"             # kept verbatim, never translated
raw "embed" ">>>FILE" : reason     # and why no other dialect can take it
```

A `define` names a pattern fragment; `<name>` in a later rule, block line or
define stands for it. It is parsed where it is used, so its slot names are
those of the using rule's kind (`vsource` and `isource` share one `wave`).

Rules are tried in file order when reading. When writing, the rule that loses
least is chosen and, among equals, the one that keeps the instance's name. A
`control` kind (options, save, ...) may be written as several statements when
no single rule holds everything, which is how `.options timeint ...` and
`.options device ...` come from one set of options; a rule of `k=slot+`
entries alone adds a statement that says an earlier one's values again
(`.options nonlin ...`).

## Patterns

What may stand on the right of a rule, and on the lines of a block.

| form | meaning |
|---|---|
| `"lit"` | a literal word; folded to lower case where the dialect folds case, unless it starts with a whole-line comment mark: such a literal is never read, and is written as given (CDL's `[ / "*.PININFO" ( ports ~":" dirs )+ ]`) |
| `~"("` | a literal glued to its neighbours when written (`v(out)`) |
| `slot` | one value into the slot; `slot*` zero or more; `slot+` one or more; `slot#1` exactly one item of a list slot; `slot#n` as many items as slot `n` holds |
| `slot~"R"` | the name must start with R; added, with a note, when writing |
| `slot*@sel=word` | when writing, only the items of list `slot` whose item at the same place of list slot `sel` is the word, case ignored: ngspice's `A1 [ nodes*@dirs=in ] [ nodes*@dirs=out ] m` splits a `verilog` instance's nodes by direction. With `+`, none is no form; a statement without `sel` has none. Only in a `write` rule |
| `path!` | a path written without quotes when it has no blank |
| `name!` | the name written in lower case (VACASK looks up the module it makes for a B source so) |
| `slot?default` | written when the slot is empty; `$other` and `$#` expand, and `$+list` is the number of items in a list slot |
| `slot:"lit"=atom` | the literal stands for a value of an atom slot (or a number in a value slot); a trailing `?` writes it even when the slot is unset |
| `slot...` | the rest of the line as text, or as one expression for a value slot |
| `-slot` | when writing, deliberately not written (a `caveat` says why) |
| `_` | any one word |
| `[ ... ]` | optional |
| `( a \| b )` | alternatives |
| `( ... )*` `( ... )+` `( ... )#n` | the group repeated, zero or more / one or more / exactly slot `n` times. Every slot in it is a list slot, written without `*`; each pass takes the next item of each (`( "f" freqs "h" harms )*` writes `f 1k h 3 f 2k h 5`). A separator may be glued on: `( ... )*","`, or `( ... )*~","` to write it tight. Groups do not nest, and hold no `{ }` or `...` |
| `<name>` | the pattern of a `define`, as if written here |
| `/` | the statement continues on the next line |
| `{ k=slot k="slot" k=[slot] k==lit k=slot! k=slot?$other k=p@s:a v(*)=slot ...rest }` | `key=value` pairs in any order: plain, quoted, vector, fixed, required, defaulted (written from another dialect when the slot is empty, a `synthesized` warning), tagged, `v(node)=value` (`v(*)=slot+` also reads bare `node value` pairs), and everything else. `k=[a b]`: two slots, written `k="a"` or, when `b` is given and is not ground, `k=["a","b"]` (VACASK's `out` of a noise analysis). `k=slot+` writes another dialect's slot once more under this key (`reli=reltol+`: HSPICE says one reltol twice), on the same line or on a later one of the lines a `control` statement is written as (Xyce says one reltol under `timeint`, `nonlin` and `nonlin-tran`); read, it takes only a repeat of the value already read, on its line or on an earlier option line, and otherwise leaves the key to later entries. Two slots one key spells (`gmin=gmin gmin=gmindc`) are written once, a loss when their values differ. `...rest?` also takes bare flags; `k==lit!@s:a` is a fixed pair that stands for `s` = `a` |

## Meaning that is not syntax

What a dialect assumes, lacks or evaluates differently, and the tables that
map its spellings to the canonical ones.

```text
implied noise ref = 0              # what the dialect assumes when it says nothing
implied options temp = $tnom       # for options, over the whole netlist; a
                                   # translation states the ones the target
                                   # assumes otherwise (HSPICE's TNOM 25)
implied vsource td1 = 0 wave=exp   # only where that slot holds that word
enum options method : trap=trap gear=gear2      # canonical = this dialect's word, written as
                                   # given, read in any case where case folds
respell xspice [=_ ]= : ...        # a node of the kind may not hold these
                                   # characters here: each `c=to` is written
                                   # as `to` (`]=`: as nothing), `x[1][2]` as
                                   # `x_1_2`. The net is renamed in its whole
                                   # scope (the top level, or a subcircuit
                                   # with its ports): every node, signal and
                                   # `.ic` value there, with `_` after the
                                   # name until no other net has it; an info
                                   # note each, in the words after `:`. A
                                   # node that is one of the characters alone
                                   # is the form's own (a vector's `[`)
move options.method -> tran.method # this dialect says it on another statement
move options.delmax -> tran.maxstep oneway   # only when writing
move tran.maxstep -> options.delmax oneway   # onto the options, said once
                                   # for the netlist: the first value, on a
                                   # new statement if there is none; another
                                   # value has no place
merge ac -> noise                  # read: noise takes what it lacks from the ac
                                   # before it, and absorbs it if only comments
                                   # stand between them
caveat tran skip_dc : UIC skips ... # a warning attached to a slot when used
caveat hdl path=*.osdi : ...       # only where the value ends so
caveat hdl path=*.va -> *.osdi : ... # and, crossing in, written with the
                                   # other suffix in its place (ngspice
                                   # loads the OSDI file OpenVAF compiles a
                                   # source to): the caveat names both.
                                   # Read back, the value stays as written
caveat read options gmin : ...     # said when a netlist of this dialect is
                                   # translated out, not into it
inert options post : ...           # a parameter that changes no result here:
                                   # left out crossing out, with an info note
inert simctl run quit : a netlist for {to} runs its analyses without it
                                   # several keys share a reason; for a kind
                                   # that is a command, the key is its word;
                                   # `{to}` is the dialect being written.
                                   # A command of no dialect (built in
                                   # Python or JSON) is the target's own,
                                   # written as given, unless only another
                                   # dialect's line names it
threshold vswitch : von voff = vt vh   # switch levels: on = vt + vh, off = vt - vh
convert pss : fund = 1 / fund      # a value this dialect says differently:
convert vsource wave=exp : td2 = td2 - td1    # a = b, a = a +/- c, a = 1 / a;
                                   # inverted when reading
invalid vsource rise=0 wave=pulse : ...  # left out (or 0) it means something
                                   # else here: an error crossing in or out
default vsource rise=0 wave=pulse : tran.step  # left out (or 0) by a dialect
                                   # that means its default by that: written
                                   # out from the netlist's first .tran
omitted vsource tau1 wave=exp : tran.step   # what this dialect itself means
                                   # by a slot left out, as measured: `a`,
                                   # `a + b` or `(a - b) / c` over a slot of
                                   # the statement, `kind.slot` of the
                                   # netlist's first such statement, a whole
                                   # number. A statement crossing to a
                                   # dialect whose line for the slot differs
                                   # or is missing is written with this value
                                   # (an error where the netlist has no
                                   # .tran); from a dialect with no line, an
                                   # `ambiguous` warning
omitted vsource tau1=0 wave=exp : tran.step  # left out or 0: a 0 crossing
                                   # into this dialect cannot be said, an
                                   # error
omitted vsource td1=0 wave=exp : tran.step zero 1e-18  # unless the line
                                   # gives the smallest value measured to be
                                   # taken as given: written for the 0, a
                                   # `synthesized` warning
omitted vsource tau2 wave=exp : tran.stop / 100 given td2  # holds where the
                                   # statement gives that slot; without it
                                   # the value plays no part
own ".check" ".dout" : ...         # statements of this dialect no kind holds:
                                   # read as text; written elsewhere, an
                                   # `unsupported` with this reason ("S*": a
                                   # first word starting so)
own model "opt" : ...              # a .model type word of the same sort
no model mos6 : ...                # this dialect has no model of the family:
                                   # a card of it is unsupported with this reason
unique param : ...                 # a parameter defined twice in one scope is
                                   # refused here: an error
unique master : ...                # a name both a model and a subcircuit define
                                   # (in any file of a project): the model and
                                   # the devices that use it by their SPICE
                                   # letter are renamed (nch__m), an info
libsections opened : ...          # the simulator opens the includes of every
                                   # section of a library, not only the one
                                   # asked for: a copy of one section
                                   # (`sprack project --section`) has the
                                   # others' includes as comments, a `caveat`
unique analysis dc ac tran beside op : ...   # the statements that count as an
                                   # analysis where a netlist with more than
                                   # one is refused: an error on each, naming
                                   # them all, with all of them written.
                                   # `beside op`: `op` counts too, and two are
                                   # taken when one is an `op`, which is then
                                   # not run: a `caveat` warning on it
hoist param from ngspice ltspice   # an instance sets only what a subcircuit's
                                   # header declares here: a parameter
                                   # statement inside one, read from a dialect
                                   # measured to take it per instance, is
                                   # written on the header (an `oneway` info,
                                   # once a file); from any other dialect it
                                   # stays, an `ambiguous` warning
reserved vt temp : ...             # parameter names the simulator refuses:
                                   # a parameter of the name is renamed
                                   # (vt__p) where it is defined and used, in
                                   # every file of a project, an info
requires dc-path error : ...       # a topology the simulator cannot solve, and
                                   # whether it is an error or a warning here:
                                   # dc-path (nodes no DC path reaches ground),
                                   # cutset (such nodes fed by a current
                                   # source; without it, dc-path with any
                                   # analysis), no-vloop, no-vlloop, no-lloop (a loop of
                                   # voltage sources, of sources and inductors,
                                   # of inductors). An `invalid` entry naming
                                   # the nodes or elements; src/passes/topology.zig
requires dc-path error [op dc ac] : ...  # only in a netlist with one of these
                                   # analyses (`tran`: one without UIC); with
                                   # no list, with any analysis
spread montecarlo                  # a block written by adding its rule to each
                                   # analysis of its body (`sweep monte=30`)
spread step "sweep"                # the same; only the rules starting with
                                   # the word are endings (`.temp` is not)
inert tran : {to} draws the circuit; ...   # with no parameter: the whole
                                   # statement changes nothing here; it is left
                                   # out, with an info note once a kind
variant ngspice                    # this dialect is that one for another reader
                                   # (cktimg: a drawing tool): not named apart
                                   # where a message lists the dialects that
                                   # have something
variation inline                   # a parameter's variation is an entry of its
                                   # own after it (`p=1 dev/gauss=0.1`): written
                                   # so here, a random function in the
                                   # parameter's definition anywhere else
apart ic nodeset : ...             # the simulator refuses a netlist with
                                   # both kinds: each statement of the second
                                   # beside one of the first is an error and
                                   # is not written
each save -> print.analysis op=dc dc ac tran noise : ...   # a kind said
                                   # here only for an analysis: written as
                                   # the other kind once for each of these
                                   # the netlist runs, the analysis's name in
                                   # the slot (or the word after `=`: Xyce
                                   # prints an .op with .print dc; one line
                                   # a word),
                                   # the slots the two share copied (Xyce's
                                   # `.print tran v(out)`), an `oneway`
                                   # info. With none of them, or a value
                                   # the other kind has no slot for, the
                                   # kind's `no` line holds
rerun alter                        # analyses run where they stand: written
                                   # again after each statement of the kind
switch "simulator lang=spice" -> hspice   # from such a line on, read with
                                   # another grammar, until the next switch
noparam jfet level=2 error : ...   # a model parameter (with that value) the
                                   # family's model here refuses: not written, a loss;
                                   # error (the card is another model now, said card
                                   # by card) or warning (the same model, once a file)
rewrite capacitor ic               # an instance parameter this dialect's device
  when   vsource                   # does not take (its `params` table lacks it),
  keep   neg={name}__ic            # said by other statements instead. Applies to
  add    vsource name=V{name}__ic pos={name}__ic neg={neg} dc={ic}
  clash  ic.values pos neg : ...   # a statement read in another dialect; the
  oneway : capacitor '{name}': ... # first block of the kind whose parameter
end                                # is given decides. `when`: the kinds this
                                   # dialect must write and the functions it
                                   # must spell, else the parameter is the
                                   # loss it was. `keep`: the statement stays,
                                   # these slots replaced, the parameter gone.
                                   # `add`: one more statement. `clash`: an
                                   # error where a statement of that kind
                                   # names, among the keys of that slot, a
                                   # node of this one. `oneway`: the note
rewrite capacitor q
  when   bsource ddt
  become bsource name={name} pos={pos} neg={neg} i=[{m}*]ddt({q})
  loss   : capacitor '{name}': {what} has no place on ...
  oneway : ...                     # `become`: another statement in its place;
end                                # every slot and parameter of the original
                                   # no template names is a `loss` error in
                                   # the words of the `loss` line, `{what}`
                                   # being the thing lost.
                                   # In a template `{x}` is slot or parameter
                                   # `x` of the original (a parameter a
                                   # template names is used up); `[...]` is
                                   # left out when a name inside has no
                                   # value; in a value slot the text is an
                                   # expression, and a value that is one is
                                   # put in parentheses unless it stands
                                   # alone as an argument. In a message
                                   # `{to}` and `{from}` are the dialects,
                                   # `{node}` the node of a clash, and a name
                                   # the original lacks is that slot of the
                                   # first statement written
plugin                             # a Verilog-A module is taken only compiled
  missing : build one with ...     # here, and named on the instance by a
  given : run {to} with ...        # device rule that says `module` (the two go
  card level warning : ...         # together: one without the other is refused).
  instance m=1 error : ...         # `missing`: what gets one, the end of the
end                                # error for a module no plugin of was given
                                   # to the translation (`--provide`). `given`:
                                   # how the one given is loaded, a caveat once
                                   # a module. `card key` and `instance key`: a
                                   # parameter a plugin's model card, or its
                                   # instance, has no place for: not written,
                                   # an error or a warning in the line's words;
                                   # `instance key=value`: at that value
                                   # leaving it out changes nothing, and
                                   # nothing is said. In a text `{to}` is this
                                   # dialect, `{module}` the module, `{file}`
                                   # the plugin given
computes resistor narrow short : R = RSH (L - 2 SHORT) / (W - 2 NARROW)
                                   # how the family's model here computes with
                                   # these parameters, as measured: said, with
                                   # the other dialect's line, in the error for
                                   # a card that has no form in one of the two
edge resistor narrow : where W - 2 DW is 0, ...
                                   # a corner where the model here computes
                                   # something else: a caveat on each card with
                                   # the parameter crossing into or out of it
no pz : Xyce has no pole-zero analysis          # the simulator lacks it, and why
no options vntol : Xyce has no ...              # one value of a kind it has: the
                                                # reason ends the error of that slot
means pwr(x, y) = pow(abs(x),y)    # what this dialect means by a function, in
means bsource pwr(x, y) = sign2(pow(abs(x),y),x)   # canonical ones (in that
                                   # kind's statements): a target without it
                                   # gets the meaning, an `oneway` info
means x ** y = pow(abs(x),y)       # the power operator: every target that
                                   # does not mean the same gets the meaning
differs pow : the exponent is cut to an integer  # a shared function or operator
                                                 # evaluated differently: a caveat
                                                 # (`negpow`: a minus after an
                                                 # operator, before `**`;
                                                 # `minuspow`: any minus before
                                                 # `**`; `andor`: `&&` and `||`)

signals                            # how recordable things are written
  v = "v(%)"
  i = "%:p"                        # forms: v vdiff i vdb vm vp vr vi all
end                                # idb im ip ir ii ix expr, and p: a
                                   # device's parameter, p(m1,gm), the
                                   # device first (ngspice "@%[%]"); a
                                   # form not listed is a signal the
                                   # dialect cannot say; `p.gm = "lx7(%1)"`
                                   # says one parameter of p its own way,
                                   # the device alone, before `p`;
                                   # `hier = ":"` joins a device's path
                                   # (x1.m1) with that; `hierl = "."` also
                                   # puts the leaf's letter first (m.x1.m1)
functions                          # canonical name = spellings here
  same abs sqrt exp
  ln = log
end
variables  temper = temp  end
operators                          # pow, xor; ternary "?" if it has c ? a : b
  pow "**" "^"
end
params resistor                    # the instance parameters a device takes,
  same ac dtemp l m>0 w            # by canonical (ngspice) name; m>0: refused
  noisy = noise                    # at zero or less; canonical = spelling
end
modelparams inductor               # a model card's parameters of a family that
  same tc1                         # were measured here, by canonical (ngspice)
  ind = l                          # name; canonical = spellings, the first
end                                # one written
modelparams resistor
  narrow = narrow / 2              # the canonical value is half the one here;
  short  = narrow / 2              # two names of one spelling: one parameter
end                                # here, for both
modelparams capacitor only         # `only`: every parameter the card takes
  same c cj cjsw defw narrow tc1 tc2 tnom   # here; any other is a `loss`
end
models
  bsim4 n = nmos level=14 | nmos level=54     # first spelling is written
  vbic npn = npn level=12 when nodes>=4 | npn level=11
                                   # `when`: the first spelling whose
                                   # conditions hold is written; `nodes>=n`,
                                   # every instance of the card has n
                                   # terminals or more (instances of both
                                   # counts: an `ambiguous` warning)
  bsimcmg n = nmos level=107 when version=107 | nmos level=111
                                   # `key=value`: the card gives that
                                   # number; the parameter is then said by
                                   # the spelling and not written (`oneway`).
                                   # A card that cannot be told (no version,
                                   # no instance in the file) gets the first
                                   # spelling without conditions, a `caveat`
  bsimcmg n = bsimcmg type=1 provided
                                   # `provided`: only as a compiled module
                                   # given to the translation (`--provide
                                   # bsimcmg=FILE`); without one, an error
                                   # that names the option. A `needs` line
                                   # may hold `{file}`: the file given
  mos1 n = nmos level=1 | nmos !level | nmos level>=99
                                   # `!key`: the card does not give it;
                                   # `key>=n`: read only, any number from n
                                   # up (a level the dialect itself takes as
                                   # this one, with a warning)
end
```

A device's instance parameters that cross into a dialect with a `params`
table for its kind are renamed to that dialect's spelling (an info
`rename`); one its device does not take is a `loss` error and is not
written. A kind without a table is not checked, and neither is what a table
ending in `same ...` leaves out: such a table only renames.

A model card that crosses between two dialects that both have a
`modelparams` table for its family gets the target's first spelling of each
parameter the source's table lists (an info `rename`), at the target's
number. What the tables do not list is copied as written, and so is every
card of a family without a table on either side, except where the
target's table says `only`: a name it does not list is then not written,
a `loss` error, whatever the source's table says. A name the source's table
lists without itself among its spellings (`narrow` where it says `narrow =
dw`) is
not a parameter of the source's model: it is not written, a `loss` warning.
Where two canonical names are one parameter of the target (`narrow` and
`short` above), the card is written only when their values are equal, as
numbers or as the same expression, one left out counting as 0; otherwise
neither is written and a `loss` error says so, with the `computes` lines of
the two dialects. A canonical name the target has no parameter for is a
`noparam` line.

Expressions are translated token by token: numbers, function names, simulator
variables and the operators that differ (`**`/`^` for power, `^` for
exclusive-or in Spectre, `!=` there with blanks: `ne " != "`). Spacing, parentheses and operand order stay as
written. A function with no spelling in the target is an error naming the
dialects that have it; so is one that nothing defines. The one
restructuring is a choice: `c ? a : b` is written `if(c, a, b)` for a
dialect that has only `if()` (LTspice), and the other way round for one that
has only `?:` (HSPICE, Spectre; ngspice's `ternary_fcn` is `if`).

A conditional block crossing into a dialect with `no cond_if` that has
either form of choice is written without the block when every branch holds
the same statements, one for one: the same kind, name, nodes and model and
the same parameter names, differing only in the values of devices, each a
number or an expression. Such a value is written as a choice between the
branches' values by their conditions (`{(c) ? (a) : (b)}` or `{if(c, a,
b)}`), nested blocks first, and an `oneway` info says so. Any other block
(no `else`, a statement or a parameter in one branch only, another model or
node, a `.param` that differs, a model card or a subcircuit in a branch) is
written as below when it stands in a subcircuit, and is otherwise the
`unsupported` error it would be, which says which of these it was.

### A subcircuit for each branch

A block that is not written as conditional values, or any block where the
target has no choice in an expression either (CDL), is written by writing
its subcircuit once for each branch, when the subcircuit's own parameters
decide every condition: the parameters of its header and the `.param`
values of its body (a later value of a name being its default) that are
numbers, or expressions of those, compared and combined with `+ - * /`,
comparisons, `&&`, `||`, `!` and parentheses. From ngspice to Xyce:

```text
.subckt cap a b                 * [sprack] 'cap' where (ic>1e9)
.param ic=1e10                  .subckt cap a b params: ic=1e10
.if (ic>1e9)                    C1 a b 1p
C1 a b 1p                       .ends cap
.else                           * [sprack] 'cap' where !(ic>1e9)
C1 a b 1p ic=ic                 .subckt cap__1 a b params: ic=1e10
.endif                          C1 a b 1p ic={ic}
.ends                           .ends cap__1
X1 n 0 cap                      X1 n 0 cap
X2 n 0 cap ic=0.5               X2 n 0 cap__1 params: ic=0.5
```

The subcircuit that the defaults select keeps the name, so a netlist that
relies on them means what it meant; the others are `<name>__<n>`, each with
the whole parameter list, and a comment above each says where it is the
one. An instance is written with the one its own values select, over the
defaults, whether the subcircuit is in the same file, in another file of a
project or in a PDK's catalogue. Blocks left in a branch are written as
conditional values, or the subcircuit is written once more for each of
their branches, up to eight in all. An `oneway` info names the subcircuits
and their conditions: the output reads back as that many subcircuits.

What stays an `unsupported` error, with the reason added to it: a condition
that uses anything else (a function, a global parameter, a parameter with
no number for its value); a branch that holds something other than devices
(ngspice takes a `.param` in a branch whichever branch holds); more than
eight subcircuits; a name `<name>__<n>` that is already declared; a block
outside any subcircuit.
A deciding value that is a constant expression (`rfmode={1}`,
`rfmode='2-1'`) is its number. One passed down from the parameters of the
subcircuit around it (`X1 a b msel rfmode=mode` in `wrap`) makes that
subcircuit a block of its own: it is written once for each of the
inner subcircuit's variants, by the same rule, `wrap` and `wrap__1`, each
instance naming its variant, at any depth. Any other value (a global
parameter, which can be swept or altered) is an `unsupported` error that
names the parameter, and the instance is not written: it is never taken
for the default one.

## Modules

A `modules` section makes the dialect one that writes a netlist as
modules (structural Verilog, `grammars/verilog.spgrammar`), never reads
one. Each line is a text the writer fills, `{x}` its places:

```text
modules
  open     "module {name} ({ports});"   # a module's first line
  port     "  {dir} {port};"            # one a port, in pin order
  net      "  wire {net};"              # one a net that is no port, sorted
  instance "  {master} {name} ({pins});"
  pin      ".{port}({net})"             # one a connection, by port name
  join     ", "                         # between ports, pins, bits of a bus
  bus      "{" "}"                      # around the nets of a port of several bits
  close    "endmodule"
  dirs     "input" "output" "inout"
end
```

A name is written as the grammar's `names` section says (above).

The top level is a module named by the first word of the title (`top`
without one), its ports those of its `ports` statement (none without one),
then each subcircuit, wherever it was defined, as a module
of its own. A port is an `output` where an instance inside drives it, an
`input` where those that use it only read it, through every level, and an
`inout` where nothing says (a `verilog` instance's `dirs` say; a subcircuit's
ports say what its own instances do). The `dirs` of a subcircuit or of
`ports`, where given, win over all of that. An `instance` names the ports of its
subcircuit, which must be in the netlist; a `verilog` instance names its
`pins`, the bits of one port joined as a bus, and is of its `module` (else
the stem of its `file`). Each leaf module's `code`, where given, is written
once after the modules. Parameters are not written (an info note, in the
words of an `inert instance params` line); every other statement is
written as the grammar's `inert` and `no` lines say: a note, or an error.

## Report codes

Every entry of a translation's report has one of these codes.
[Reading the report](simulators.md#reading-the-report) shows an entry of each.

| code | severity | meaning |
|---|---|---|
| `untranslated` | error | no rule of the source grammar understood the line |
| `unsupported` | error | the target has no statement, model family, function or operator for it |
| `loss` | error or warning | one value of a statement has no place in the target form |
| `invalid` | error or warning | the input is wrong or cannot be right in the target |
| `synthesized` | warning | the target needs a value the source did not give; one was written |
| `caveat` | warning | written, but the two simulators do not mean quite the same |
| `ambiguous` | warning | the same text means different things in the two dialects |
| `rename` | info | a name got the device letter the target needs, or a parameter the target's spelling or number |
| `oneway` | info | written in a form the target's own grammar does not read back |
| `cosmetic` | info | something without meaning was not written (an analysis label) |

## A dialect derived from another

`grammars/<name>.derive` names a base grammar, the kinds and directive heads
the derived dialect leaves out, and the lines it adds after `---`;
`python3 -I tools/derive_grammar.py grammars/<name>.derive` writes
`grammars/<name>.spgrammar` from them, and `zig build lint` fails while the
two differ. `cktimg` (the netlist cktImg draws schematics from) is ngspice
without analyses, outputs or options, which it leaves out with a note, and
without the devices cktImg refuses. `espice` is ngspice with Verilog-A loaded by
`.hdl "x.va"`, its instances' `m` written `mfactor`, and a `verilog`
instance an N card: its nodes, its bridge parameters, its model, with a
`.model <model> <module>` card a model and a `.verilog "x.v"` line a source
(two `once` sections).

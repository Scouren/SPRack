# The .spgrammar reference

One `.spgrammar` file describes one simulator's language: how its text is cut
into words, the form of each statement, and what it means where its syntax
does not say. SPRack reads and writes the language from this file alone.
[Adding a simulator](adding-a-simulator.md) builds one step by step; start
there. This page lists every directive, by the question it answers:
[which directive says it](#which-directive-says-it).

A file is a list of directives, and `#` starts a comment. The first is
`dialect <name>`. Kinds and slots are the vocabulary `sprack info` prints;
naming anything else is an error with the file and the line.

After it, `format <name>` starts another netlist of the same file: one a tool
that is no simulator takes, such as CDL in `hspice.spgrammar` and structural
Verilog in `ngspice.spgrammar`. It is written by its name and is in no list of
simulators.

## lexer

How the text is cut into lines, words and numbers. Each line is optional.

```text
lexer
  case      insensitive            # or: sensitive
  title     yes                    # first line is a title; optional prefix: yes "// ";
                                   # yes unless ".lib": such a line is a statement
  comment   line "*"               # whole-line comments
  comment   tail "$" ";"           # trailing comments
  comment   script "$ " ";"        # trailing comments of a control script, which
                                   # need no blank before them ($x is a variable)
  comment   paths ".lib"           # lines of these words have those too: $X is
                                   # part of the path
  comment   glued ";"              # a trailing comment without a blank before it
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
                                   # or: quotes '"' string (the default);
                                   # quotes '"' string unquoted-in-expr: ... but
                                   # {"a/2"} is {a/2} (ngspice)
  values    strict                 # or: idents (a bare name may be a value), or:
                                   # strict but vsource (in that kind a parameter
                                   # the netlist defines may)
  scale     meg=6 k=3 m=-3 u=-6    # suffix = power of ten; longest match wins
  readscale _=0 %=-2               # accepted when reading, never written
  oddscale  mil=25.4e-6            # multipliers that are not powers of ten
  units     ignore                 # letters after a number; or: after-scale
  numbers   strict                 # a malformed number (3.3.0) is refused
  vectors   comma except tc        # `[a, b]` and `ic=1, 0` written with commas, a
                                   # `tc=1m 1u` with blanks; or: space
  end       ".end"                 # nothing behind it is read, or: ".end" goes-on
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
needs resistor ... end             # lines written once if the kind, or a model
                                   # of the family, is used. `{file}` is the
                                   # module given for it (--provide),
                                   # `{file|own.osdi}` the simulator's own else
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
  ident    "A-Za-z_$" "A-Za-z0-9_$" integers   # subcircuit or a model may
  escape   whole "'" "'"           # hold: its first characters and the rest,
  keywords model subckt ends ...   # `integers` where digits alone are a name,
end                                # and the words it may not be. Any other is
                                   # escaped: `whole` between two marks
                                   # (VACASK's 'a[0]'), or `each`, a mark before
                                   # every such character (Spectre's B\[0\]).
                                   # Read, the marks are dropped
script cards                       # a control script of another dialect is followed
                                   # and written as this one's own lines (below)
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

## Which directive says it

A netlist is read into one canonical form and written from it. The rules
above say how a line looks. Everything else that is true of one simulator
and not of the canonical form is a line of its grammar too: the engine knows
no simulator by name. Find the question in the left column.

| what is true of the simulator | directive |
|---|---|
| **Expressions** | |
| It binds operators its own way (`-2**2`, `a && b \|\| c`) | [`precedence`](#operators-and-how-they-bind) |
| It spells a function, a variable or an operator its own way | [`functions`, `variables`, `operators`](#functions-variables-operators) |
| Its function or operator computes something else than the canonical one | [`means`](#a-function-that-computes-something-else) |
| It lacks one that other functions can make | [`says`](#a-function-it-lacks) |
| No line above says it exactly | [`differs`](#a-difference-no-expression-says) |
| **Parameters** | |
| A name in a subcircuit is looked for in some order | [`lookup`](#where-a-name-is-looked-for) |
| A default in a header is computed its own way | [`states`, `derived`, `hoist`](#defaults-in-a-subcircuits-header) |
| `m` on an instance does not multiply all there is inside | [`multiplier`](#a-multiplier-on-a-subcircuit) |
| It refuses a parameter's name, or one defined twice | [`reserved`, `unique param`](#names-it-refuses) |
| **Defaults** | |
| It assumes a value when the line gives none | [`implied`, `omitted`, `default`, `invalid`](#a-value-left-out) |
| It holds errors to some tolerance by itself | [`tolerances`](#tolerances) |
| It takes an `ic=` or an `.ic` in some analyses only | [`initial`](#an-initial-value) |
| A source with a waveform is worth something else in `.op` | [`wavedc`](#a-source-without-time) |
| It counts the steps of a sweep with no tolerance | [`stepcount`](#a-sweep-by-its-step) |
| **Values and slots** | |
| It has another word for a value of a closed set | [`enum`](#words-of-a-closed-set) |
| It says a value on another statement, or as another quantity | [`move`, `merge`, `convert`](#a-value-said-elsewhere) |
| It stops on some numbers | [`takes`](#numbers-it-stops-on) |
| A slot is written, but does not mean quite the same | [`caveat`](#written-but-not-quite-the-same) |
| A parameter changes no result | [`inert`](#a-parameter-that-changes-nothing) |
| **Devices and models** | |
| Its instances take these parameters | [`params`](#instance-parameters) |
| A model family is spelled so, its card takes these parameters | [`models`, `modelparams`, `noparam`](#model-cards) |
| A device needs other statements to say a parameter | [`rewrite`](#one-statement-as-several) |
| It takes Verilog-A so, and digital Verilog so | [`verilog-a`, `verilog`](#verilog-a-and-verilog) |
| A Verilog-A module needs a card, or a plugin | [`modulecard`, `plugin`](#verilog-a-modules) |
| `options.scale` does not multiply a size | [`unscaled`](#sizes-the-scale-option-does-not-reach) |
| Which bin of a binned model it picks, or none | [`bins`, `nobins`](#binned-models) |
| A name of digits needs the device's letter | [`digitname`](#the-rest) |
| **The netlist** | |
| It cannot do this at all | [`no`, `own`](#what-it-does-not-have) |
| It runs one analysis, or refuses two statements together | [`unique analysis`, `apart`, `each`](#statements-it-refuses-together) |
| It cannot solve some circuits | [`requires`](#circuits-it-cannot-solve) |
| It is run so, and calls its results so | [`run`](#running-it) |

Three habits keep a grammar right:

* **Measure, then write.** Run a small deck in the simulator, and put what it
  printed in a comment above the line. A line written from a manual says so.
* **Say why.** The text after ` : ` is what the user reads. `{to}` in it is
  the dialect being written.
* **Never leave a difference unsaid.** A difference that has a line is
  translated or warned of. One that has none is silently wrong.

## Expressions

An expression is parsed by the source's rules into a tree, and the tree is
written by the target's. Parentheses go in where the two bind differently:
`-2**2` from a dialect where the minus binds first is `(-2)**2` in one where
the power does.

The canonical meaning of a function or an operator is the mathematical one,
on real numbers: `1/2` is 0.5, `pow(-2,3)` is -8, `mod` keeps the sign of its
first operand, a comparison gives 1 or 0. `sprack info` lists them all. A grammar says only where its simulator departs from that.

### Operators and how they bind

```text
precedence                         # tightest first; one line, one level
  sign not                         # `sign` is a minus or a plus before its operand
  pow right                        # `right`: a**b**c is a**(b**c); without it (a**b)**c
  mul div mod idiv
  add sub
  lt gt le ge
  eq ne
  and
  or
  ternary right                    # c ? a : b
end
```

`alone` after an operator says it does not chain (`sign not alone`: `- -a`
is an error there), or that nobody has measured how it does: parentheses are
then always written. An operator that is not listed binds as in C. A
dialect with no `precedence` section binds as in C throughout, the power
tighter than the sign.

### Functions, variables, operators

```text
functions                          # canonical name = its spellings here
  same abs sqrt exp                # spelled as the canonical name
  ln = log                         # the first spelling is written, all are read
end
variables
  temper = temp
end
operators                          # only those spelled differently from C, plus:
  pow "**" "^"                     # the power, which C has not
  ternary "?"                      # it has c ? a : b; without it, if(c, a, b)
  and " && "                       # with the blanks it wants
end
```

A function that is in no list is one the simulator does not have. It is an
error in a translation into it, unless a `says` line makes it.

### A function that computes something else

`means` gives what the dialect's own function or operator computes, in
canonical ones. It is about reading: a target that means the same keeps the
name, any other gets the expression.

```text
means x ** y = pow(abs(x),y)               # ngspice drops the sign of the base
means bsource pow(x, y) = pow(abs(x),y)    # only in statements of this kind; `bsource`
                                           # also in a device's value that reads the circuit
means u2(x) = min(max(x,0),1)              # a function only this dialect has
means x / y = int(x/y) when x y integer    # only where the condition holds
```

Lines for one function are tried in order and the first whose condition
holds is used, so the special cases come first.

### A function it lacks

`says` is the other direction: how a canonical function is written here when
the dialect lacks it, or means something else by its own.

```text
says sgn(x) = (x>0)-(x<0)
says bsource ln(x) = ln(max(x,1e-38)) when x live
says x ** y = x ** y when x number         # leave it as it is in this case
says x ** y = pow(x,y)
```

The right side is canonical, and is itself written by this grammar's rules.

### Conditions

`means`, `says` and `differs` take a condition, `when` or `unless`, then the
arguments it is about, then one word. All the arguments named must be so.

| word | the argument is |
|---|---|
| `live` | read from the circuit (a probe, or the time), so a solver may meet it at 0 |
| `positive` | known not to be below 0 |
| `number` | a number written out |
| `integer`, `even`, `odd`, `fraction` | a number that is so |
| `round` | made of numbers alone, each of a whole value, however written (`2.0`) |
| `whole` | perhaps a whole number: a name, or digits without a point |

### A difference no expression says

`differs` puts a `caveat` on every expression that uses the function or
operator in a translation into the dialect.

```text
differs nint : halves round away from zero (nint(2.5) is 3), not to even
differs pow(x, y) unless y number : the exponent is cut to an integer first
```

Use it last. If `means` or `says` can state the difference, the translation
is right; `differs` only warns that it may not be.

`differs negpow` is for a dialect that reads a minus right after another
operator and before a power apart from its `precedence`, as ngspice's .param
does: it is a number's own sign, `1+-2**2` is `1+(-2)**2`, and of any other
base it is the exponent's, `1+-x**2` is `1+x**(-2)`. A translation out of it
writes that; the caveat is left for a power after a power (`2**-2**2`).

## Parameters and subcircuits

### Where a name is looked for

```text
lookup own caller top              # a name in a subcircuit's expression: its own
                                   # parameters, then those of the subcircuits it
                                   # is called from, then the netlist's
lookup top own by parhier=global   # what an option of the netlist changes it to
```

The first line is what the simulator does by itself. Where two dialects
would find another parameter for the same name, the value the source finds
is written on the header and on the instances, with an info note.

### Defaults in a subcircuit's header

```text
states default : ...               # a header `w=wn` takes the netlist's wn even
                                   # where the subcircuit has one of its own
derived x = "" : x__v = isstring(x) ? (value) : x
                                   # an instance may not set a parameter whose
                                   # default names another. Such a parameter is
                                   # declared as "" and read under x__v
hoist param from ngspice ltspice   # an instance sets only what the header
                                   # declares: a parameter statement inside the
                                   # body, from a dialect measured to take it per
                                   # instance, is written on the header (an
                                   # `oneway` info). From any other dialect it
                                   # stays, an `ambiguous` warning
```

### A multiplier on a subcircuit

```text
multiplier declared : ...          # m=3 on an instance multiplies nothing by
                                   # itself: it is written as a parameter the
                                   # subcircuit hands on to its devices
multiplier declared isource : ...  # only devices of these kinds are missed
multiplier replaces : ...          # it takes the place of a device's own m,
                                   # where others multiply the two
```

### Names it refuses

```text
reserved vt temp : ...             # a parameter of the name is renamed (vt__p)
                                   # wherever it is defined and used
unique param : ...                 # one defined twice in a scope is an error
unique master : ...                # a model and a subcircuit of one name: the
                                   # model is renamed (nch__m), with its devices
respell xspice [=_ ]= : ...        # a node of the kind may not hold these
                                   # characters: `x[1]` is `x_1` in its whole
                                   # scope, with `_` added until no other net has
                                   # the name
```

## Defaults

### A value left out

Four directives, by what is known:

| directive | use it when |
|---|---|
| `implied kind slot = value` | the default is a fixed value |
| `omitted kind slot : formula` | the default is computed from the netlist |
| `default kind slot : kind.slot` | this dialect needs the default written out |
| `invalid kind slot : why` | leaving it out means something no other dialect has |

```text
implied noise ref = 0
implied options tnom = 25          # over the whole netlist: a translation states
                                   # it where the target assumes another
implied vsource td1 = 0 wave=exp   # only where that slot holds that word

omitted vsource tau1 wave=exp : tran.step
omitted vsource tau2 wave=exp : tran.stop / 100 given td2
omitted vsource td1=0 wave=exp : tran.step zero 1e-18

default vsource rise=0 wave=pulse : tran.step
invalid vsource rise=0 wave=pulse : ...
```

An `omitted` formula is `a`, `a + b` or `(a - b) / c`, over a slot of the
statement, `kind.slot` of the netlist's first such statement, and whole
numbers. `slot=0`: a 0 is taken for left out as well. `given slot`: only
where the statement gives that one. `zero 1e-18`: the smallest value that is
taken as given, which is written for a 0. A statement crossing to a dialect
with another line, or with none, is written with the value of this one.

### Tolerances

What the simulator holds errors to when the netlist sets no option:

```text
tolerances
  reltol = 1e-3
  vntol  = 1e-6
  reltol = 1e-2 in tran            # only in these analyses
end
```

A translation into a simulator that is looser by itself states the source's
value, with an info note, so that a result does not change because of it. A
tolerance the target cannot say is a warning and not an error: it is no part
of the circuit.

### An initial value

```text
initial uic : ...                  # ic= on a device acts in a .tran with UIC alone
initial solved : ...               # in a transient that solves the DC point, alone
initial tran : ...                 # in every transient
initial always : ...               # at every operating point, .dc and .ac too
initial ic tran : ...              # the same, of what an `.ic` gives a node
```

A target that would use an `ic=` where the source does not gets it left out;
the other way round is a `caveat`.

### A source without time

What a source with a waveform is worth in `.op`, `.dc` and `.ac`:

```text
wavedc start : ...                 # its DC value; the waveform's start without one
wavedc zero : ...                  # its DC value; 0 without one
wavedc ignored alter 'instance("{name}") type="{wave}"' : ...
                                   # the waveform's start whatever its DC value,
                                   # and the command that switches it off and on
```

Where the target means another by the same line the value is written out, and
the `ignored` command stands before the analyses that need it.

### A sweep by its step

```text
stepcount dc start stop step points sweep : ...
```

It loses the last point of `0 0.7 0.1`, since 0.7 / 0.1 is a hair under 7. A
sweep of a whole number of steps is written by its number of points.

## Values and slots

### Words of a closed set

```text
enum options method : trap=trap gear=gear2   # canonical = this dialect's word
```

### A value said elsewhere

```text
move options.method -> tran.method           # it is said on another statement
move options.delmax -> tran.maxstep oneway   # only when writing
merge ac -> noise                            # a noise analysis takes what it lacks
                                             # from the ac before it
convert pss : fund = 1 / fund                # the same slot, another quantity:
convert vsource wave=exp : td2 = td2 - td1   # where that slot holds that word
convert vsource z0 : dc = dc / 2             # where that slot has a value
                                             # a = b, a = a op c (+ - * /),
                                             # a = 1 / a; inverted when reading
threshold vswitch : von voff = vt vh         # on = vt + vh, off = vt - vh
smooth vswitch : on=1 off=0 ron=1 roff=1e6   # goes smoothly between those two and
                                             # remembers nothing; a card's defaults
poly products                                # a polynomial's coefficients count
                                             # x1*x2 and x2*x1 apart
poly slope                                   # one coefficient of one input is the
                                             # slope, not the constant
```

`move` onto the options is said once for the netlist: the first value wins,
and another value has no place.

### Numbers it stops on

```text
takes ac points whole >= 1 : Xyce stops on a sweep without a whole number of points
takes ac fstart > 0 : ...
takes dc src V* I* : ...           # the devices it takes there, by their letters
```

A number outside is an `invalid` error with the text. An expression is not
checked.

### Written, but not quite the same

```text
caveat tran skip_dc : UIC skips ...          # a warning when the slot is used
caveat read options gmin : ...               # said when a netlist of this dialect
                                             # is translated out, not into it
caveat hdl path=*.osdi : ...                 # only where the value ends so
caveat hdl path=*.va -> *.osdi : ...         # and written with the other suffix
```

### A parameter that changes nothing

```text
inert options post : ...                     # left out, an info note
inert into options post : ...                # also out of another dialect's netlist
inert simctl run quit : ...                  # for a command, its words
inert simctl "set color*" : ...              # ... with the first word behind it; `*`: any end
inert tran : {to} draws the circuit ...      # with no parameter: the statement
```

## Devices and models

### Instance parameters

```text
params resistor                    # by canonical (ngspice) name
  same ac dtemp l m>0 w            # m>0: refused at zero or less
  noisy = noise                    # canonical = spelling here
  without mulu0                    # not taken, beside a `same ...`
end
```

A parameter the target's table spells otherwise is renamed (an info
`rename`), and one it lacks is a `loss` error and not written. A kind without
a table is not checked, nor is what a table ending in `same ...` leaves out.

### Model cards

```text
models                             # family polarity = type and fixed parameters
  bsim4 n = nmos level=14 | nmos level=54      # the first is written, all are read
  vbic npn = npn level=12 when nodes>=4 | npn level=11
  bsimcmg n = nmos level=107 when version=107 | nmos level=111
  bsimcmg n = bsimcmg type=1 provided
  mos1 n = nmos level=1 | nmos !level | nmos level>=99
end
```

* `when nodes>=n`: every instance of the card has that many terminals.
  `when key=value`: the card gives that number, which the spelling then says.
  The first spelling whose conditions hold is written. A card that cannot be
  told gets the first without conditions, and a `caveat`.
* `provided`: only as a compiled module given to the translation
  (`--provide bsimcmg=FILE`). A `needs` line may hold `{file}`.
* `!key`: the card does not give it. `key>=n`: read only, any number from n
  up.

```text
modelparams inductor               # the parameters of a family that were measured
  same tc1
  ind = l                          # canonical = spellings, the first is written
end
modelparams resistor
  narrow = narrow / 2              # the canonical value is half the one here;
  short  = narrow / 2              # two names of one spelling: one parameter
end
modelparams capacitor only         # every parameter the card takes: any other is
  same c cj cjsw defw              # a `loss` error, and from here into another
                                   # dialect it is left out with a warning
end
noparam jfet level=2 error : ...   # a parameter (with that value) the model here
                                   # refuses: not written. `error` where the card is
                                   # another model without it, else `warning`
computes resistor narrow short : R = RSH (L - 2 SHORT) / (W - 2 NARROW)
                                   # what the model computes with these, for the
                                   # message of a card that has no form in the target
edge diode ikf : above its knee ...
                                   # it computes something else with the parameter: a
                                   # warning on each card that gives it
edge diode ikf jsw : ...           # only on a card that gives both
edge bsim4 device sa sc when version<4.8 : ...
                                   # of parameters of the device: a warning, once a model, where
                                   # it crosses to a dialect without such a line. No
                                   # version on the card is the newest
no model mos6 : ...                # it has no model of the family
```

A card between two dialects that both have a table for its family gets the
target's spelling and number for each parameter in the source's table. The
rest is copied as written, except where the target's table says `only`. A
name the source's table lists without itself among its spellings (`narrow`
where it says `narrow = dw`) is no parameter of the source's model: it is
not written, a `loss` warning. Where two canonical names are one parameter
of the target, the card is written only when their values are equal, one
left out counting as 0; otherwise neither is, and a `loss` error says so.

### Sizes the scale option does not reach

```text
unscaled capacitor w l             # by model family: these instance parameters are
unscaled bsimsoi w l ad^2 as^2     # metres whatever `options.scale` says; `^2` an area
unscaled bsim4 sa sb unless version<4.6
```

A size one of two dialects scales and the other does not is written with the
factor (`w=2` under `scale=1u` as `w=2u`), or without it on the way back.

### Binned models

```text
nobins : ...                       # it picks no bin of `nch.1`, `nch.2`, ... by an
                                   # instance's size
```

An instance is then written with the bin its size is in where that is a
number, else once for each bin, in a conditional block on `w` and `l`.

```text
bins total named : ...             # it picks a bin by the whole width; an instance may
                                   # name a card itself (`nch.1`)
bins finger                        # by the width of one finger, W/NF
```

The source decides which: its `options.wnflag` where the netlist or a library
gives one, else its `bins` line. A target with a word for `wnflag` is told; one
without gets the card by its name where the sizes are numbers and `named`
allows it, and else a warning that ends in the text of its line.

### One statement as several

A parameter the dialect's device does not take can be said by other
statements. The first block of the kind whose parameter is given decides.

```text
rewrite capacitor ic
  when   vsource                   # kinds it must write, functions it must spell;
                                   # else the parameter is the loss it was
  keep   neg={name}__ic            # the statement stays, these slots replaced
  add    vsource name=V{name}__ic pos={name}__ic neg={neg} dc={ic}
  clash  ic.values pos neg : ...   # an error where a statement of that kind names
                                   # a node of this one among the keys of that slot
  oneway : capacitor '{name}': ... # the note
end
rewrite capacitor q
  when   bsource ddt
  become bsource name={name} pos={pos} neg={neg} i=[{m}*]ddt({q})
                                   # another statement in its place
  loss   : capacitor '{name}': {what} has no place on ...
                                   # for each value no template names
  oneway : ...
end
```

`rewrite resistor r live` is for a slot whose value reads the circuit
(`r='1k*(1+v(a,b))'`), in a simulator whose device is constant.

In a template `{x}` is slot or parameter `x` of the original, `{x|1}` is 1
where it has none, and `[...]` is left out when a name inside has no value. In a value slot the text is an
expression: a value that is one is put in parentheses unless it stands alone
as an argument. In a message `{to}` and `{from}` are the dialects, `{node}`
the node of a clash, and a name the original lacks is that slot of the first
statement written.

### Verilog-A and Verilog

Every grammar says both, with a reason:

```text
verilog-a source : ...             # the netlist names the .va file
verilog-a source compiled : ...    # ... or one already compiled (OSDI)
verilog-a compiled : ...           # a compiled file alone
verilog-a plugin : ...             # given to the simulator, not in the netlist
verilog-a none : ...
verilog modules : ...              # digital modules run beside the circuit
verilog none : ...
```

`none` is the error of a circuit that has one. What is taken needs a rule for
`hdl` or `verilog`, or a `plugin` block; `zig build` checks that it is there.

### Verilog-A modules

```text
modulecard : ...                   # an instance names a model card, never the
                                   # module itself: one that names a module of an
                                   # `hdl` file gets a card (`model m m`)
plugin                             # a module is taken only compiled, and named on
  missing : build one with ...     # the instance by a device rule that says
  given : run {to} with ...        # `module` (the two go together)
  card level warning : ...
  instance m=1 error : ...
end
```

`missing` ends the error for a module no plugin of was given to the
translation (`--provide`), and `given` is a caveat once a module, `{file}`
the plugin. `card key` and `instance key` name a parameter a plugin has no
place for, an error or a warning; `instance key=value`: at that value nothing
is said.

## The netlist

### What it does not have

```text
no pz : Xyce has no pole-zero analysis       # a kind
no options vntol : Xyce has no ...           # one value of a kind it has
own ".check" ".dout" : ...                   # statements no kind holds: read as
                                             # text, `unsupported` elsewhere
own model "opt" : ...                        # a .model type word of that sort
no *analysis : it runs none                  # every kind of the class that no other
inert * : ...                                # line is about; `*` alone, of any class
```

A finished grammar has a rule or a `no` line for every kind.

### Statements it refuses together

```text
unique analysis dc ac tran beside op : ...   # it runs one analysis: an error on
                                   # each where there are more. `beside op`: two are
                                   # taken when one is an `op`, a `caveat` on it
apart ic nodeset : ...             # both in one netlist stop it: the second kind is
                                   # an error, and not written
apart ac options.method : ...      # only a value of the second: left out, a warning
each save -> print.analysis op=dc dc ac tran noise : ...
                                   # it says this only for an analysis: written once
                                   # for each of these the netlist runs, its name
                                   # (or the word after `=`) in the slot
spread montecarlo                  # a block written by adding its rule to each
spread step "sweep"                # analysis in it; with a word, only the rules
                                   # that start with it
rerun alter                        # analyses run where they stand, so they are
                                   # written again after each of these
```

### Circuits it cannot solve

```text
requires dc-path error : ...
requires dc-path error [op dc ac] : ...      # only beside one of these analyses
                                             # (`tran`: one without UIC)
```

| topology | what it is |
|---|---|
| `dc-path` | nodes no DC path reaches ground from |
| `cutset` | such nodes, fed by a current source |
| `no-vloop` | a loop of voltage sources |
| `no-vlloop` | a loop of voltage sources and inductors |
| `no-lloop` | a loop of inductors |

The `invalid` entry names the nodes or the elements, an error or a warning as
the line says.

### The rest

```text
signals                            # how recordable things are written: v vdiff i
  v = "v(%)"                       # vdb vm vp vr vi all idb im ip ir ii ix expr p.
  i = "%:p"                        # One not listed cannot be said
  p.gm = "lx7(%1)"                 # one device parameter its own way, before `p`
  col = "%"                        # a column by its own name (`onoise_total`)
  level = "%"                      # what a measurement holds a signal against, where
                                   # that reads the circuit: a signal, no expression
  hier = ":"                       # joins a path through subcircuits (x1:n); with
end                                # `hierl` the leaf's letter also goes before a
                                   # device's (m.x1.m1)
digitname letter : ...             # a device named `1` is r1: a name is an
                                   # identifier there
switch "simulator lang=spice" -> hspice      # from such a line on, read with
                                   # another grammar, until the next switch
libsections opened : ...           # it opens the includes of every section of a
                                   # library, not only the one asked for
variation inline                   # a parameter's variation is an entry of its own
                                   # after it (`p=1 dev/gauss=0.1`)
```

### Running it

How `Circuit.simulate` runs the simulator and reads what it wrote:

```text
run ngspice                        # the program, found on PATH or by $SPRACK_NGSPICE
  version -v                       # what it prints its version for
  command -b -r {raw} -o {log} {deck}
  all     -a                       # more words, where the circuit saves nothing by name
  plugin  -plugin {files}          # how it is given compiled Verilog-A modules
  log     run.log
  raw     *=out.raw                # the result file, by the kind of analysis
  raw     op={out}.op{n} ...       # `{n}` counts those of the kind
  format  raw                      # SPICE's raw file; or: post (HSPICE)
  option  post=1 probe             # options a run needs; a flag only where it saves
  save    format=raw file=out.raw  # it records what a print lists: its parameters
  sweep   "v(v-sweep)" "i(i-sweep)"   # the axis of a sweep of a voltage, of a current
  case    lower                    # the case of its names, where it has one
  alias   id ids bsim4 psp103      # `id` is `ids` in models of these families
  vector  v = "v(%)"               # what the file calls v(net), i(device),
  vector  p.gm = "@%1[gm]"         # p(device,param): forms as in `signals`
end
```

## Conditional blocks

A block crossing into a dialect with `no cond_if` is written as a choice in
each value when every branch holds the same statements, one for one: the
same kind, name, nodes, model and parameter names, differing only in the
values of devices. `r=1k` in one branch and `r=2k` in the other is
`r={(c) ? (1k) : (2k)}`, nested blocks first, and an `oneway` info says so.
Any other block is written as below when it stands in a subcircuit, and is
otherwise an `unsupported` error that says why.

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

## A script as cards

ngspice's `.control` block is a program. A dialect without one that says `script cards` gets it followed line by line,
by what the source's grammar says of its own commands:

```text
commands                           # what a command is for = its words here
  same let print alter foreach end
  write = write wrdata
end
settings                           # the variables that steer the simulator itself:
  same temp units curplot          # the temperature, the angle's unit, the result
  file = filetype wr_*             # looked at, the layout of a file that is written
end
vectors                            # what a function of a formula computes: mag, db, ph
  ph  = ph phase                   # (-pi to pi), cph (past it), real, imag, max, min,
  max = vecmax maximum             # empty (a vector to be filled), or a canonical
  ln  = ln log                     # function of one value
end
constants
  pi = 3.141592653589793
end
```

| of the script | as a card |
|---|---|
| an analysis | itself; the netlist's own, once, by `run` |
| `print`, `write`, `wrdata` | a `.print` of the analysis before it; a number that measurements give is a `.meas ... param=` |
| `meas` | a `.meas`; a bare name is a node's voltage |
| `let` | nothing by itself: written out where a later line names it |
| `alter`, `alterparam`, `set temp` before the first run | the netlist's own value |
| ... in a loop, or between runs that ask the same | a `.step` over the values, one for each loop; an `.alter` each where they are no product of lists |
| `reset` in a loop, and random numbers in the netlist | a `.mc` of as many runs |
| a command of an `inert simctl` line | nothing, and a note |

A formula of a small signal is kept as its two parts, and as the product it is: `db(v(a)/v(b))` is `vdb(a)-vdb(b)`.
What no card says is an error with its reason, where it is asked for; a script whose runs hang on a result, or that
measures one thing in one run and another in the next, is refused whole, for half of it would be another answer.

## Modules

A `modules` section makes the dialect one that writes a netlist as
modules (the `format verilog` of `ngspice.spgrammar`), never reads one. Each line is a text the writer fills, `{x}` its places:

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

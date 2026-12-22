# Reading HTTP/1.1 requests

This example reads the head of an HTTP/1.1 request, proved against a written grammar. It has the grammar, a function in AnTT that reads a request, the proofs that the two agree, and in [`request`](request/src/lib.rt) a parser in Rattle, `request::parse`, proved against that function, the rule for the `Host` field included ([#151](https://github.com/openrattleorg/rattle/issues/151)). The program [`read`](read/src/main.rt) runs it on standard input. The web stack's server does not use it.

## Why

A request often passes through several programs, such as a proxy and then a server. If they read the same bytes differently, an attacker can hide one request inside another. This is called request smuggling. It comes from grammars that are written in prose, and from parsers that each forgive something else.

## What is proved

[`Grammar.antt`](grammar/src/Grammar.antt) follows the rules of [RFC 9112](https://www.rfc-editor.org/rfc/rfc9112) and [RFC 9110](https://www.rfc-editor.org/rfc/rfc9110), and names the section of each. `IsHead front found` says that the bytes `front` are the head `found`. [`Reading.antt`](grammar/src/Reading.antt) has the function `head`, which takes a head from the start of a text. [`Heads.antt`](grammar/src/Heads.antt) proves two theorems about heads.

- **`head_reads`**: the function finds a head just where the grammar has one, and gives the same one and the same rest.
- **`one_head`**: no text starts with two different heads, however it goes on. So two programs that keep to this grammar agree on what a head says and on where it ends.

[`Lines.antt`](grammar/src/Lines.antt) proves the same two things for a single field line: `field_line_sound` and `field_line_complete` say that `field_line` reads just the lines the grammar allows, and gives the same field and the same rest. [`Runs.antt`](grammar/src/Runs.antt) has the laws of `All` and `Stops`, and the soundness and completeness of the small readers (`after`, `run`, `digit`, `and_then`) that `Heads` and `Lines` build on.

[`Host.antt`](grammar/src/Host.antt) and [`Requests.antt`](grammar/src/Requests.antt) add the rule of RFC 9112 section 3.2 for the `Host` field: an HTTP/1.1 request has exactly one, any request has at most one, and the value is a host with an optional port (RFC 9110 section 7.2), or empty. `request` is `head` plus that rule, and `request_reads` and `one_request` are the two theorems again for it. The rule is a function, like the others in `Host.antt`, not a relation. The value is stricter than RFC 3986 section 3.2.2: a name is letters, digits and `- . _ ~` (no percent escapes, no sub-delimiters, which host confusion tricks use), and an IP-literal is checked by its bytes only (hex digits, `:` and `.`), not by how they group. IPvFuture is refused.

[`Values.antt`](grammar/src/Values.antt) proves that the short definition of a field's value in the grammar is what the rules of RFC 9110 come to. [`Examples.antt`](grammar/src/Examples.antt) has requests that are read, and some known tricks that are refused.

## The parser in Rattle

`request::parse(input: &[u8]) -> Parsed` is `#[total]` and has no `requires`: it takes any bytes. It reads at the start of the input, leaves what follows the head alone, copies no text, and gives the parts of a head as offsets. [`request/proofs/Request.antt`](request/proofs/Request.antt) states what is proved, in the words of the grammar:

- `Complete`: `request` of the grammar reads this head and this rest; the offsets lie in order within the bytes of the head.
- `Complete` also says where each part is, not only which bytes it has. The method starts the input, and one space is between it and the target. ` HTTP/x.y` and CRLF follow the target, and each field line starts where the line before it ended. A field's name starts its line and `:` follows it, only spaces and tabs stand around the value, and an empty value is at the CR of its line. The empty line comes next, and `length` ends it. [`request/proofs/Places.antt`](request/proofs/Places.antt) proves that two results that keep to this for one input are the same.
- Every `IsRequest` at the start of the input is read as it is, whatever follows it, and there is one at most.
- Not `Complete`: no start of the input is a request.
- `Refused`: no continuation of the input is a request.
- `Incomplete`: the input has no head yet, and some continuation of it is a head. That head may still break the `Host` rule, so no clause says that some continuation is a request. For the same reason the clauses do not say which of `Incomplete` and `Refused` is given for an unfinished head that already has two `Host` fields, or one with a bad value: either would keep them. This parser answers `Incomplete` there until the head ends, which is tested, not proved.

[`request/proofs/Witnesses.antt`](request/proofs/Witnesses.antt) has written-out inputs that force each of the three results, and results with the right bytes at a wrong place that are refuted, and [`request/src/tests.rt`](request/src/tests.rt) runs the parser. Any two digits of a version are read, as in the grammar, and only HTTP/1.1 needs a `Host`: `HTTP/1.2` or `HTTP/2.7` without one is a request too. There are no limits on the size of a head or the number of its fields, and the fields are collected in a `Vec`. The proofs do not say that there is memory for it: if `parse` is refused memory as that `Vec` grows, the process [aborts](../../docs/REFERENCE.md#a-panic-aborts), and there is no result. `#[total]` does not exclude that. From `rattle/`:

```sh
bazel build //examples/http/request:request
bazel test //examples/http/request:request_test
```

## Running it

[`read`](read/src/main.rt) reads all of standard input, gives it to `request::parse` and writes what that found. No other code here reads a request: the bytes that `read` prints of one, it cuts from the input at the offsets that `parse` gives. From `rattle/`:

```sh
printf 'GET /a HTTP/1.1\r\nHost: a\r\nD:\r\n\r\nXY' | bazel run //examples/http/read
```

```
status complete
method 474554
target 2f61
version 1 1
fields 2
field 486f7374 61
field 44 -
consumed 32
suffix_len 2
suffix 5859
end
```

Bytes are written in hex, two digits each, and `-` stands for none, so the input and the suffix may hold any bytes. A `field` line has a name and its value, without the blanks around it, in the order of the request. `consumed` is the length of the head, and `suffix` is all that follows it, which may be a body, another request or anything else.

A refused input gives `status refused` and `end`, and one that ends too soon `status incomplete` and `end`. The exit status tells them apart:

| Status | Meaning |
|---|---|
| 0 | The input starts with a request |
| 1 | Refused: no continuation of the input is a request |
| 2 | Incomplete: the input has no head yet. A closed standard input reads as an empty one |
| 3 | Standard input can't be read |
| 4 | Standard output can't be written. Part of the answer may have been written |

```sh
printf 'GET  /a HTTP/1.1\r\n\r\n' | bazel run //examples/http/read        # status refused, exit 1
printf 'GET /a HTTP/1.1\r\nHost: a\r\n' | bazel run //examples/http/read   # status incomplete, exit 2
```

### What is and isn't proved of `read`

The build proves that `read` does not panic. That includes that each offset it cuts at lies in the input, which follows from what `parse` proves. No contract says what it reads or writes: that it takes all of standard input, prints what `parse` found and exits with these statuses is only tested, by [`read/run.sh`](read/run.sh):

```sh
bazel test //examples/http/read:run_test
```

What it assumes and uses:

- **I/O.** It waits for the end of its input, with no time limit, so a sender that never closes keeps it waiting. A long answer is written in several parts.
- **Memory.** It holds the whole input in one `Vec`, one entry for each field in another, and about 64 KiB of text to be written. There is no limit on the first two. If it is refused memory, it [aborts](../../docs/REFERENCE.md#a-panic-aborts) with `SIGTRAP` (status 133 in a shell) and says nothing, and a system that runs short may kill it instead. Neither is an answer about the input. Under a `ulimit -v` too low for the 256 MiB of address space that an executable reserves, it dies by `SIGSEGV`.
- **Compiler and system.** It is built for x86-64 Linux only. A proof is worth what the checker, the compiler and the assumed contracts of the system are: see [what a verdict claims](../../docs/THREAT_MODEL.md).

## Where it is strict

Where RFC 9112 leaves a recipient a choice, the grammar takes the strict side:

| In the request | RFC 9112 | Here |
|---|---|---|
| More than one space, or a tab, between the parts of the request line | May be accepted (section 3) | Refused |
| A line that ends with LF alone | May be accepted (2.2) | Refused |
| CR without LF in a field's value | Refuse it, or replace it with a space (2.2) | Refused |
| A field's value that goes on in the next line | Refuse it, or replace the break with spaces (5.2) | Refused |
| A space before the first field | Refuse it, or skip the line (2.2) | Refused |
| A space between a field's name and the colon | Must be refused (5.1) | Refused |
| An empty line before the request line | Should be skipped (2.2) | Refused: the caller can skip it |

## The web stack's parser

The web stack's parser, [`stack/http`](../../../stack/http/README.md), reads a head with [`src/head.rt`](../../../stack/http/src/head.rt), a Rattle crate whose contract says that when it returns a head, `request` reads the same head and leaves the same rest. It copies the grammar files that its proofs use (`stack/http/specs.py` keeps the copies equal to [`grammar/src`](grammar/src)). It may refuse more than the grammar, never less. [`Cases.antt`](grammar/src/Cases.antt) still proves what `request` does with each request head in [`stack/http/src/heads.txt`](../../../stack/http/src/heads.txt), and the tests of that crate hold the parser to the same list.

## What isn't covered

- The four forms of a request target. The grammar takes any run of visible ASCII characters. So it does not say that a `Host` is to be ignored when the target is in absolute form (RFC 9112 section 3.2.2), and the web stack's parser, which reads only a path, refuses such a target.
- What fields mean. Apart from `Host`, it doesn't look at `Content-Length` or `Transfer-Encoding`. So nothing is said yet about where the body ends, which is the other half of request smuggling.
- Limits on the size of a head. A server needs one.
- Responses.
- The server that runs. The web stack's server reads HTTP/1.1 requests with [`stack/http`](../../../stack/http/README.md), which has its own reader and its own proof, described above, and does not use `request::parse`. Nothing here proves anything of the rest of that crate or of the server.

## Checking it

```sh
../antt/target/release/antt check examples/http/grammar/src   # from rattle/
```

That checks the grammar only. The build checks the proofs of the parser and of the program, and the tests run the parser and the program. From `rattle/`:

```sh
bazel build //examples/http/request:request //examples/http/read
bazel test //examples/http/request:request_test //examples/http/read:run_test
```

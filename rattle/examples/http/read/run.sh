#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Runs the example on requests, on refused and unfinished inputs, and on input and output that fail. Each
# answer is compared byte for byte, so the test fails if the program stops asking the parser.
set -euo pipefail

read_request=$PWD/$1
cd "$TEST_TMPDIR"

# expect STATUS OUTPUT: runs on the file `input`.
expect() {
    local status=0
    "$read_request" < input > output 2> errors || status=$?
    printf '%s' "$2" > expected
    cmp expected output
    [ "$status" = "$1" ]
    [ ! -s errors ]
}

hex() {
    od -An -v -tx1 | tr -d ' \n'
}

# A request, a repeated field, a value with blanks around it, an empty value, and what follows the head.
printf 'GET /a HTTP/1.1\r\nhOsT: a\r\nX: \t b  c \t\r\nX:\r\n\r\nXY' > input
expect 0 'status complete
method 474554
target 2f61
version 1 1
fields 3
field 684f7354 61
field 58 62202063
field 58 -
consumed 45
suffix_len 2
suffix 5859
end
'

# Bytes of every value after the head, none of them read as text.
all=$(for i in {0..255}; do printf '%02x' "$i"; done)
{ printf 'GET / HTTP/1.0\r\n\r\n'; for i in {0..255}; do printf "\\x$(printf '%02x' "$i")"; done; } > input
expect 0 "status complete
method 474554
target 2f
version 1 0
fields 0
consumed 18
suffix_len 256
suffix $all
end
"

# The two numbers of a version, each in its place, and a second empty line, which is left in the suffix.
printf 'GET / HTTP/2.7\r\n\r\n\r\n' > input
expect 0 'status complete
method 474554
target 2f
version 2 7
fields 0
consumed 18
suffix_len 2
suffix 0d0a
end
'

# Another method, a longer target and other digits, with nothing after the head.
printf 'DELETE /abc/d?e/ HTTP/3.8\r\n\r\n' > input
expect 0 'status complete
method 44454c455445
target 2f6162632f643f652f
version 3 8
fields 0
consumed 29
suffix_len 0
suffix -
end
'

# A number that is written with a zero.
printf 'GET / HTTP/1.0\r\n\r\n0123456789' > input
expect 0 'status complete
method 474554
target 2f
version 1 0
fields 0
consumed 18
suffix_len 10
suffix 30313233343536373839
end
'

# Two requests sent one behind the other: only the first head is read. All that follows it, here a whole request,
# and before that a body in the second input, is left in the suffix.
printf 'GET /b HTTP/1.1\r\nHost: a\r\n\r\n' > second
{ printf 'GET / HTTP/1.1\r\nHost: a\r\n\r\n'; cat second; } > input
expect 0 "status complete
method 474554
target 2f
version 1 1
fields 1
field 486f7374 61
consumed 27
suffix_len 28
suffix $(hex < second)
end
"
{ printf 'hello'; cat second; } > after
{ printf 'POST /a HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\n'; cat after; } > input
expect 0 "status complete
method 504f5354
target 2f61
version 1 1
fields 2
field 486f7374 61
field 436f6e74656e742d4c656e677468 35
consumed 48
suffix_len 33
suffix $(hex < after)
end
"

# A method, a target and a field's name that are longer than in the requests above, each printed whole.
printf 'OPTIONS /index.html HTTP/1.1\r\nHost: a\r\nContent-Length: 0\r\n\r\n' > input
expect 0 'status complete
method 4f5054494f4e53
target 2f696e6465782e68746d6c
version 1 1
fields 2
field 486f7374 61
field 436f6e74656e742d4c656e677468 30
consumed 60
suffix_len 0
suffix -
end
'

# The lowest and the highest digits, each followed by one byte that is left in the suffix: LF, a space, and a
# byte that no part of a head may have there.
for row in '0.1 \n 0a 0 1' '9.9 \x20 20 9 9' '1.0 \x80 80 1 0'; do
    read -r version byte written major minor <<< "$row"
    printf "GET / HTTP/$version\r\n\r\n$byte" > input
    expect 0 "status complete
method 474554
target 2f
version $major $minor
fields 0
consumed 18
suffix_len 1
suffix $written
end
"
done

# A method that often has a body is read before any byte of one is there.
printf 'POST / HTTP/1.0\r\n\r\n' > input
expect 0 'status complete
method 504f5354
target 2f
version 1 0
fields 0
consumed 19
suffix_len 0
suffix -
end
'

# The printer of `read` has no contract, so only these tests say that it prints a part byte for byte. In the next
# requests each part has every byte that the grammar lets stand in it: a method and a field's name are a token, a
# target is visible ASCII, and a value is visible ASCII, space, tab and 0x80 to 0xff, with no blank at either end.
# The first request has each of these sets once. The second repeats them: the value is then over 200000 bytes long
# and each other part over 1000. The expected hex is what od makes of the same bytes.
# bytes FIRST LAST: the bytes with these values
bytes() {
    local byte
    for ((byte = $1; byte <= $2; byte++)); do
        printf "\\x$(printf '%02x' "$byte")"
    done
}
# repeat COUNT FILE: the file, that many times
repeat() {
    local i
    for ((i = 0; i < $1; i++)); do cat "$2"; done
}
printf '%s' '!#$%&'\''*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz' > token
bytes 33 126 > visible
{ cat visible; printf ' \t'; bytes 128 255; } > field_bytes
for copies in '1 1 1 1' '14 11 14 900'; do
    read -r methods targets names values <<< "$copies"
    repeat "$methods" token > method
    repeat "$targets" visible > target
    repeat "$names" token > name
    repeat "$values" field_bytes > value
    { cat method; printf ' '; cat target; printf ' HTTP/1.0\r\n'; cat name; printf ': '; cat value; printf '\r\n\r\n'; } \
        > input
    expect 0 "status complete
method $(hex < method)
target $(hex < target)
version 1 0
fields 1
field $(hex < name) $(hex < value)
consumed $(wc -c < input)
suffix_len 0
suffix -
end
"
done

# A request as a browser might send it: capitals and ':' in the target and the values, small letters in the method,
# and a byte above ASCII.
printf 'get /A?B=%%41 HTTP/1.1\r\nHost: Example.COM:8080\r\nUser-Agent: Mozilla/5.0 (X11) \x80\r\n\r\n' > input
expect 0 "status complete
method $(printf 'get' | hex)
target $(printf '/A?B=%%41' | hex)
version 1 1
fields 2
field $(printf 'Host' | hex) $(printf 'Example.COM:8080' | hex)
field $(printf 'User-Agent' | hex) $(printf 'Mozilla/5.0 (X11) \x80' | hex)
consumed 82
suffix_len 0
suffix -
end
"

# Refused for its syntax, and for the rule for the Host field.
printf 'GET / HTTP/1.1\nHost: a\r\n\r\n' > input
expect 1 'status refused
end
'
printf 'GET / HTTP/1.1\r\n\r\n' > input
expect 1 'status refused
end
'

# An empty method or target, a byte that does not belong, a version that is not HTTP/ and two digits, http in small
# letters, LF or CR alone, no colon or name, a name that is close to Host, a value of Host that no name or address
# has, and two Host fields. Some do not end a line. The last ones are whole requests but for one thing that a
# lenient program might repair before it asks the parser: an empty line or a space before the request line, a
# space too many in that line, a value that goes on in the next line, a space before the first field or before a
# colon, CR within a value, and a byte order mark before the method. Each text is a format of printf.
for text in \
    ' / HTTP/1.0\r\n\r\n' \
    'GET  HTTP/1.0\r\n\r\n' \
    '"ET / HTTP/1.0\r\n\r\n' \
    'GET\x00/ HTTP/1.0\r\n\r\n' \
    'GET \x80 HTTP/1.0\r\n\r\n' \
    'GET / TTP/1.0\r\n\r\n' \
    'GET / HTTP/1\x000\r\n\r\n' \
    'GET / HTTP/:.0\r\n\r\n' \
    'GET / HTTP/1.:\r\n\r\n' \
    'GET / HTTP/1.0\r\n\n' \
    'GET / HTTP/1.0\r\n.\n' \
    'GET / HTTP/1.0\r\nA: b\n\r\n' \
    'GET * HTTP/2.7\r\nA:\x00x\r\nB: y\r\nC: z\r\n\r\n' \
    'GET / HTTP/1.0\r\nHost: a@b\r\n\r\n' \
    'GET / HTTP/1.0\r\nHost: [g]\r\n\r\n' \
    'GET / HTTP/1.0\r\nHost: [::1\t:80\r\n\r\n' \
    'GET  HTTP' \
    'GET /\x00' \
    'GET\t/ HTTP/1.0\r\n\r\n' \
    'GET /\tHTTP/1.0\r\n\r\n' \
    'GET / HTTP/1,0\r\n\r\n' \
    'GET / HTTP/1.0\r\x00' \
    'M-1 * HTTP/9.9\r\nh ' \
    'GET / HTTP/1.0\r\n:' \
    'GET /a HTTP/1.1\r\nHost: a\r\x00' \
    'GE / HTTP/1.0\r\n\r;' \
    '/' \
    'GET \x7f HTTP/1.0\r\n\r\n' \
    'GET / HTTP/1.0\r\nX: \x7f\r\n\r\n' \
    'GET / HTTP/1.0\r\nX: \x0b\r\n\r\n' \
    'GET / HTTP/1.1\r\nHost:%%a\r\n\r\n' \
    'GET / HTTP/1.0\r\nHost: [%%]\r\n\r\n' \
    'GET / HTTP/1.0\r\nHost: a::\r\n\r\n' \
    'GET / HTTP/1.1\r\nHostx: a\r\n\r\n' \
    'GET / HTTP/1.1\r\nHose: a\r\n\r\n' \
    'GET / HTTP/1.1\r\nXost: a\r\n\r\n' \
    'GET / HTTP/1.1\r\nHxst: a\r\n\r\n' \
    'GET / HTTP/1.1\r\nHoxt: a\r\n\r\n' \
    'GET / HTTP/1.1\r\nHost: a\r\nHost: a\r\n\r\n' \
    'GET / http/1.0\r\n\r\n' \
    'GET / HTTP//.0\r\n\r\n' \
    'GET / HTTP/1./\r\n\r\n' \
    '\r\nGET / HTTP/1.0\r\n\r\n' \
    '\nGET / HTTP/1.0\r\n\r\n' \
    ' GET / HTTP/1.0\r\n\r\n' \
    'GET  / HTTP/1.0\r\n\r\n' \
    'GET /  HTTP/1.0\r\n\r\n' \
    'GET / HTTP/1.0 \r\n\r\n' \
    'GET / HTTP/1.0\r\nX: a\r\n b\r\n\r\n' \
    'GET / HTTP/1.0\r\n X: a\r\n\r\n' \
    'GET / HTTP/1.0\r\nX : a\r\n\r\n' \
    'GET / HTTP/1.0\r\nX: a\rb\r\n\r\n' \
    '\xef\xbb\xbfGET / HTTP/1.0\r\n\r\n'; do
    printf "$text" > input
    expect 1 'status refused
end
'
done

# Ended too soon.
printf 'GET / HTTP/1.1\r\nHost: a\r\n\r' > input
expect 2 'status incomplete
end
'
: > input
expect 2 'status incomplete
end
'
for text in 'GET ' 'GET * HTTP/2' 'GET / HTTP/' 'GET / HTTP/1.' 'GET / HTTP/1.0' 'GET * HTTP/2.7\r\nA' \
    'GET * HTTP/2.7\r\nA:' 'GET / HTTP/1.0\r\nHost: aaaaaaaaaaaaaaaaaaaaaaaaaa\r\n' \
    'GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n' 'GET / HTTP/1.1\r\nHost: a@b\r\n'; do
    printf "$text" > input
    expect 2 'status incomplete
end
'
done

# All of standard input is read, though it comes through a pipe in parts: the head is cut in two, and so is
# what follows it. A program that reads once, or stops when the head ends, gets only the first part of one.
status=0
{
    printf 'GET / HTTP/1.1\r\n'
    sleep 1
    printf 'Host: a\r\n\r\nX'
    sleep 1
    printf 'Y'
} | "$read_request" > output 2> errors || status=$?
[ "$status" = 0 ]
printf '%s\n' 'status complete' 'method 474554' 'target 2f' 'version 1 1' 'fields 1' 'field 486f7374 61' \
    'consumed 27' 'suffix_len 2' 'suffix 5859' 'end' > expected
cmp expected output
[ ! -s errors ]

# A closed standard input reads as an empty one.
status=0
"$read_request" <&- > output 2> errors || status=$?
[ "$status" = 2 ]
printf 'status incomplete\nend\n' > expected
cmp expected output
[ ! -s errors ]

# Large: a long method, target and name, many fields, a long value and a long suffix, which are longer than
# what is gathered before a write.
# letters COUNT LETTER
letters() {
    head -c "$1" /dev/zero | tr '\0' "$2"
}
{
    letters 1000 M
    printf ' /'
    letters 10000 t
    printf ' HTTP/1.1\r\nHost: a\r\n'
    letters 1000 L
    printf ': '
    head -c 200000 /dev/zero | tr '\0' v
    printf '\r\n'
    for ((i = 0; i < 20000; i++)); do printf 'A: b\r\n'; done
    printf '\r\n'
} > head_part
head -c 3000000 /dev/zero > zeros
cat head_part zeros > input
{
    printf 'status complete\nmethod '
    letters 1000 M | hex
    printf '\ntarget 2f'
    letters 10000 t | hex
    printf '\nversion 1 1\nfields 20002\nfield 486f7374 61\nfield '
    letters 1000 L | hex
    printf ' '
    head -c 200000 /dev/zero | tr '\0' v | hex
    printf '\n'
    for ((i = 0; i < 20000; i++)); do printf 'field 41 62\n'; done
    printf 'consumed %d\nsuffix_len 3000000\nsuffix ' "$(wc -c < head_part)"
    hex < zeros
    printf '\nend\n'
} > expected
"$read_request" < input > output 2> errors
cmp expected output
[ ! -s errors ]

# A directory can't be read, and nothing can be written to /dev/full.
status=0
"$read_request" < . > output 2> errors || status=$?
[ "$status" = 3 ]
[ ! -s output ]
[ "$(cat errors)" = 'read: cannot read standard input' ]
printf 'GET / HTTP/1.0\r\n\r\n' > input
status=0
"$read_request" < input > /dev/full 2> errors || status=$?
[ "$status" = 4 ]
[ "$(cat errors)" = 'read: cannot write standard output' ]
# Nor can the answer to a refused or an unfinished input.
for text in 'GET  HTTP' 'GET '; do
    printf "$text" > input
    status=0
    "$read_request" < input > /dev/full 2> errors || status=$?
    [ "$status" = 4 ]
    [ "$(cat errors)" = 'read: cannot write standard output' ]
done

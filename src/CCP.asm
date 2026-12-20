;-----------------------------------------------------------------------------
; .DPM Console Command Processor
;-----------------------------------------------------------------------------
; © 2026 OpenCP/M+3 contributors
; © D. 'Xalior' Rimron-Soutter, license: https://opensource.org/license/mit
;
; Adapted from the command processor of OpenCP/M +3, src/ccp/miniccp.zpa at
; commit b30341c of https://github.com/damieng-zx/opencpm-plus3, made to fit
; CP/M 2.2 and DP/M. Its licence is drive/docs/licences/LICENSE.opencpm.
;
; This file is assembled on its own into CCP.COM, an image of the CCP at
; CCP_A. The kernel reads CCP.COM from its install folder at every cold and
; warm boot, so another CCP.COM can replace it. Any CCP.COM must start with
; the two jumps at ENTRY: the BIOS enters at CCP_A+3 with the user in the high
; nibble of C and the drive in the low, and the file must fit below the BDOS
; at BDOS_A. CBUFF and CIBUFF are where CP/M 2.2's CCP has them, for the
; command line the kernel writes there before it enters at CCP_A.
;
; Every built-in command is entered with HL = the text after its name, spaces
; skipped, and A = its first character, and returns to main_loop. A command
; that cannot go on jumps to error, which prints the word at word_ptr and "?".
;-----------------------------------------------------------------------------
    DEVICE zxspectrumnext
    OPT reset --zxnext --syntax=abfw
    CSPECTMAP CCP.map

    INCLUDE "inc/addresses.asm"                 ; CCP_A, TBUFF_A
    INCLUDE "inc/ascii.asm"                     ; KERNEL_KEYBOARD.CR, LF, ESC

        ORG     CCP_A

ccp_start:
        DISPLAY "ccp ORG\t:\t",/H,$

        MODULE CCP
BDOS            EQU     $0005               ; The BDOS entry in page zero
LINE_MAX        EQU     100                 ; Longest command line
PAGE_LINES      EQU     consoleRows-2       ; Lines TYPE shows at a time
DIR_COLUMNS     EQU     5                   ; Names on a line of DIR
STACK_MIN       EQU     48                  ; Least room for the stack

ENTRY:
        jp      run_entry
        jp      prompt_entry

; The command line, as BDOS function 10 takes it
MBUFF:
        db      LINE_MAX
CBUFF:
        db      0                           ; Its length
CIBUFF:
        ds      LINE_MAX+1, 0

;-----------------------------------------------------------------------------
; Entry and the command loop
;-----------------------------------------------------------------------------
run_entry:
        ld      a, 1
        jr      enter
prompt_entry:
        xor     a
enter:
        ld      sp, stack
        push    af
        push    bc
        ld      c, 13                       ; Reset the disk system, which selects drive A
        call    BDOS
        pop     bc
        push    bc
        ld      a, c
        swapnib
        and     $0F
        call    set_user
        pop     bc
        ld      a, c
        and     $0F
        call    set_drive
        call    sub_find
        pop     af
        or      a
        jr      nz, run_line

main_loop:
        ld      sp, stack
        ld      de, TBUFF_A
        call    set_dma
        call    sub_next
        jr      c, .console
        ld      a, '$'
        call    show_prompt
        ld      hl, CIBUFF
        call    print_text
        call    poll_key                    ; A key stops the submit file
        jr      z, run_line
        call    sub_kill
        jr      main_loop
.console:
        ld      a, '>'
        call    show_prompt
        call    read_console

; Run the line in the buffer: end it with 0, fold it to capitals and look its
; first word up
run_line:
        ld      hl, CIBUFF
        ld      a, (CBUFF)
        add     hl, a
        ld      (hl), 0
        ld      hl, CIBUFF
.fold:
        ld      a, (hl)
        or      a
        jr      z, .start
        cp      'a'
        jr      c, .next
        cp      'z'+1
        jr      nc, .next
        res     5, (hl)
.next:
        inc     hl
        jr      .fold
.start:
        ld      bc, main_loop               ; Where a command returns to
        push    bc
        ld      hl, CIBUFF
        call    skip_spaces
        ret     z                           ; An empty line
        cp      ';'
        ret     z                           ; A comment
        ld      (word_ptr), hl

        inc     hl                          ; "d:" alone selects a drive
        ld      a, (hl)
        cp      ':'
        jr      nz, lookup
        inc     hl
        call    skip_spaces
        jr      nz, lookup
        ld      hl, (word_ptr)
        ld      a, (hl)
        sub     'A'
        cp      26
        jp      nc, error

; Select drive A, 0 for A:
set_drive:
        ld      e, a
        ld      c, 14
        jp      BDOS

; Find the word at word_ptr in the command table. The word must end where the
; name does, at a delimiter; "." does not end it, so DIR.X is a file name.
lookup:
        ld      de, commands
.next:
        ld      hl, (word_ptr)
        ld      a, (de)
        or      a
        jp      z, run_program              ; The end of the table
.char:
        ld      a, (de)
        inc     de
        or      a
        jr      z, .end
        cp      (hl)
        inc     hl
        jr      z, .char
.rest:
        ld      a, (de)                     ; Another command: step over its name
        inc     de
        or      a
        jr      nz, .rest
        jr      .skip
.end:
        ld      a, (hl)
        cp      '.'
        jr      z, .skip
        call    is_delim
        jr      z, .found
.skip:
        inc     de                          ; And over its routine's address
        inc     de
        jr      .next
.found:
        ex      de, hl
        ld      c, (hl)
        inc     hl
        ld      b, (hl)
        push    bc
        ex      de, hl
        ld      (word_ptr), hl              ; What error shows until there is an argument
        jp      skip_spaces                 ; And from there to the routine

commands:
        db      "DIR", 0
        dw      cmd_dir
        db      "ERA", 0
        dw      cmd_era
        db      "LIST", 0
        dw      cmd_list
        db      "TYPE", 0
        dw      cmd_type
        db      "SAVE", 0
        dw      cmd_save
        db      "REN", 0
        dw      cmd_ren
        db      "USER", 0
        dw      cmd_user
        db      "CLS", 0
        dw      cmd_cls
        db      "EXIT", 0
        dw      cmd_exit
        db      0

; Print the word at word_ptr, up to a space, and "?". A submit file that is
; running ends here. Does not return to the command.
error:
        call    crlf
        ld      hl, (word_ptr)
        call    skip_spaces
.char:
        ld      a, (hl)
        inc     hl
        or      a
        jr      z, .end
        cp      ' '
        jr      z, .end
        call    putc
        jr      .char
.end:
        ld      a, '?'
        call    putc
        call    sub_kill
        jp      main_loop

;-----------------------------------------------------------------------------
; Built-in commands
;-----------------------------------------------------------------------------

; DIR [@] [d:][name]: list the files that match, every file when there is no
; name. Files with the system attribute show only with "@".
cmd_dir:
        ld      b, 0
        cp      '@'
        jr      nz, .name
        ld      b, $80
        inc     hl
.name:
        ld      a, b
        ld      (list_system), a
        call    get_name
        jr      nz, .list
        ld      hl, fcb+1
        ld      b, 11
.all:
        ld      (hl), '?'
        inc     hl
        djnz    .all
.list:
        call    list_files
        ret     nz
no_files:
        ld      de, msg_no_files
        jp      print

; ERA [d:]name: list the files that match, system files too, and erase them. A
; name that is all wildcards asks first, and takes the answer from the next
; line of a submit file that is running. ^C or ESC during the list leaves
; every file.
cmd_era:
        call    get_name
        jp      z, error
        ld      hl, fcb+1
        ld      b, 11
        ld      a, '?'
.all:
        cp      (hl)
        jr      nz, .erase
        inc     hl
        djnz    .all
        ld      de, msg_all
        call    print
        call    sub_next
        ld      hl, CIBUFF
        push    af
        call    nc, print_text
        pop     af
        call    c, read_console
        ld      a, (CIBUFF)
        and     $5F
        cp      'Y'
        ret     nz
.erase:
        ld      a, $80
        ld      (list_system), a
        call    list_files
        ret     c
        jr      z, no_files
        ld      c, 19
        jp      fcb_call

; REN new=old. One drive serves both names, whichever of them gives it.
cmd_ren:
        call    get_one_name
        push    hl
        ld      hl, fcb
        ld      de, TBUFF_A                 ; The new name, while fcb takes the old one
        ld      bc, 12
        ldir
        pop     hl
        call    skip_spaces
        cp      '='
        jr      z, .old
        cp      '_'
        jp      nz, error
.old:
        inc     hl
        call    get_one_name
        ld      hl, fcb
        ld      a, (TBUFF_A)
        or      a
        jr      z, .rename                  ; The new name has no drive
        ld      b, a
        ld      a, (hl)
        or      a
        jr      z, .drive                   ; The old name has none
        cp      b
        jp      nz, error
.drive:
        ld      (hl), b
.rename:
        ld      hl, TBUFF_A
        ld      de, fcb+16
        ld      bc, 12
        ldir
        ld      c, 17                       ; Is the old name there?
        call    fcb_call
        inc     a
        jp      z, no_files
        ld      c, 23
        call    fcb_call
        inc     a
        ret     nz
        ld      de, msg_exists
        jr      print

; SAVE n name: write n pages of 256 bytes from TPA_A to a file, in place of
; one of that name
cmd_save:
        call    get_number
        push    af
        call    get_one_name
        ld      c, 19
        call    fcb_call
        ld      c, 22
        call    fcb_call
        inc     a
        jr      z, .full
        pop     af
        ld      l, a
        ld      h, 0
        add     hl, hl                      ; HL = records
        ld      de, TPA_A
.record:
        ld      a, h
        or      l
        jp      z, close
        dec     hl
        push    hl
        push    de
        call    set_dma
        ld      c, 21
        call    fcb_call
        pop     hl
        add     hl, 128
        ex      de, hl
        pop     hl
        or      a
        jr      z, .record
        call    close
.full:
        ld      de, msg_no_space
        call    print
        jp      main_loop                   ; Which drops what is on the stack

; Print a new line and the text at DE, up to "$"
print:
        push    de
        call    crlf
        pop     de
print_here:
        ld      c, 9
        jp      BDOS

; LIST name: TYPE to the LST: device, with no stops and TABs as spaces
cmd_list:
        xor     a
        jr      cmd_type.start
; TYPE name: show a text file up to its ^Z, a page at a time. ^C or ESC stops
; either.
cmd_type:
        ld      a, PAGE_LINES
.start:
        ld      (type_page), a
        ld      (type_lines), a
        xor     a
        ld      (list_column), a
        call    get_one_name
        call    open
        jp      z, error
        call    crlf
.record:
        ld      c, 20
        call    fcb_call
        or      a
        jr      nz, close
        ld      hl, TBUFF_A
        ld      b, 128
.char:
        ld      a, (hl)
        and     $7F
        cp      KERNEL_KEYBOARD.CTR_Z
        jr      z, close
        ld      c, a
        ld      a, (type_page)
        or      a
        ld      a, c
        jr      z, .list
        call    putc
        cp      KERNEL_KEYBOARD.LF
        jr      nz, .next
        ld      a, (type_lines)
        dec     a
        ld      (type_lines), a
        jr      nz, .next
        ld      a, PAGE_LINES               ; The end of a page
        ld      (type_lines), a
.wait:
        call    poll_key
        jr      z, .wait
        jr      c, close
.next:
        inc     hl
        djnz    .char
        call    poll_key
        jr      nc, .record

; Close the file of fcb
close:
        ld      c, 16
; BDOS function C on fcb
fcb_call:
        ld      de, fcb
        jp      BDOS

; The character A of a LIST, at list_column of its line
cmd_type.list:
        ld      de, list_column
        cp      KERNEL_KEYBOARD.TAB
        jr      z, .tab
        call    list_out
        ld      a, c
        cp      KERNEL_KEYBOARD.CR
        jr      z, .margin
        cp      KERNEL_KEYBOARD.LF
        jr      z, .margin
        ld      a, (de)
        inc     a
        ld      (de), a
        jr      cmd_type.next
.margin:
        xor     a
        ld      (de), a
        jr      cmd_type.next
.tab:
        ld      c, ' '
        call    list_out
        ld      a, (de)
        inc     a
        ld      (de), a
        and     7
        jr      nz, .tab
        jr      cmd_type.next

; Send C to the LST: device. Keeps BC, DE, HL.
list_out:
        push    hl
        push    de
        push    bc
        ld      e, c
        ld      c, 5
        call    BDOS
        pop     bc
        pop     de
        pop     hl
        ret

; USER n: select user 0 to 15
cmd_user:
        call    get_number
        cp      16
        jp      nc, error
; Select user A, unless it is selected already: the BDOS closes every file
; when it selects one
set_user:
        push    af
        call    get_user
        pop     de
        cp      d
        ret     z
        ld      e, d
        jr      get_user.call
; A = the current user
get_user:
        ld      e, $FF
.call:
        ld      c, 32
        jp      BDOS

; CLS: clear the screen
cmd_cls:
        ld      de, msg_cls
        jp      print_here

; EXIT: end DP/M and return to NextZXOS, through function $00 of DPM control
; in the BIOS jump table, found from the warm boot address at $0001, as
; EXIT.COM does. Does not return.
cmd_exit:
        ld      hl, (REBOOT_A+1)
        add     hl, BIOS_CONTROL_OFS
        ld      c, 0
        jp      (hl)

;-----------------------------------------------------------------------------
; Programs
;-----------------------------------------------------------------------------

; Run the .COM file the word at word_ptr names. It is looked for on the drive
; given, or the current one, for the current user and then for user 0, and
; last, when no drive is given, on drive A for user 0. The program runs with
; the user and drive that were selected.
run_program:
        ld      hl, (word_ptr)
        call    get_one_name
        ld      (tail_ptr), hl
        ld      hl, fcb+9
        ld      a, (hl)
        cp      ' '
        jp      nz, error                   ; A command has no type
        ld      (hl), 'C'
        inc     hl
        ld      (hl), 'O'
        inc     hl
        ld      (hl), 'M'
        call    get_user
        push    af
        call    open
        jr      nz, .load
        xor     a
        call    set_user
        call    open
        jr      nz, .load
        ld      hl, fcb
        ld      a, (hl)
        or      a
        jr      nz, .none
        inc     (hl)                        ; Drive A
        call    open
        jr      nz, .load
.none:
        pop     af
        call    set_user
        jp      error

; Read the file to the TPA. When the next record has no room below the CCP it
; goes to the default buffer, to see if the file ends there.
.load:
        ld      de, TPA_A
.record:
        push    de
        ld      hl, CCP_A-128
        or      a
        sbc     hl, de                      ; Carry: no room
        push    af
        jr      nc, .dma
        ld      de, TBUFF_A
.dma:
        call    set_dma
        ld      c, 20
        call    fcb_call
        pop     bc                          ; C = the flags of the comparison
        pop     hl
        or      a
        jr      nz, .loaded
        bit     0, c
        jr      nz, .too_big
        add     hl, 128
        ex      de, hl
        jr      .record
.too_big:
        call    close
        pop     af
        call    set_user
        call    sub_kill
        ld      de, msg_bad_load
        jp      print
.loaded:
        call    close                       ; Nothing holds the file while the program runs
        pop     af
        call    set_user

        ld      hl, (tail_ptr)              ; The first two arguments as FCBs
        ld      de, TFCB_A
        call    next_name
        ld      de, TFCB_A+16
        call    next_name
        ld      hl, (tail_ptr)              ; The rest of the line as the command tail
        ld      de, TBUFF_A+1
        ld      b, -1
.tail:
        ld      a, (hl)
        ld      (de), a
        inc     hl
        inc     de
        inc     b
        or      a
        jr      nz, .tail
        ld      a, b
        ld      (TBUFF_A), a
        ld      de, TBUFF_A
        call    set_dma
        call    crlf
        ld      sp, stack
        call    TPA_A
        ld      sp, stack                   ; The program ended with RET
        ld      a, (USERDRIVE_A)
        and     $0F
        call    set_drive
        jp      main_loop

; Open the file of fcb. Z if there is none.
open:
        ld      c, 15
        call    fcb_call
        inc     a
        ret

; The DMA address = DE
set_dma:
        ld      c, 26
        jp      BDOS

;-----------------------------------------------------------------------------
; Reading the command line
;-----------------------------------------------------------------------------

; Read a line from the console into the buffer
read_console:
        ld      de, MBUFF
        ld      c, 10
        jp      BDOS

; HL = the first character from HL on that is not a space or a TAB, and A =
; it. Z at the end of the line.
skip_spaces:
        ld      a, (hl)
        inc     hl
        cp      ' '
        jr      z, skip_spaces
        cp      KERNEL_KEYBOARD.TAB
        jr      z, skip_spaces
        dec     hl
        or      a
        ret

; Z if the character A ends a name or a word. Keeps A, BC, DE, HL.
is_delim:
        push    hl
        push    bc
        ld      hl, delims
        ld      bc, DELIMS_LEN
        cpir
        pop     bc
        pop     hl
        ret
delims:
        db      0, " ", KERNEL_KEYBOARD.TAB, ".=_:;<>"
DELIMS_LEN      EQU     $-delims

; A = the decimal number, 0 to 255, at HL; HL = the character after it.
; Anything else is an error.
get_number:
        ld      (word_ptr), hl
        call    skip_spaces
        jr      z, bad_word
        ld      b, 0
.digit:
        ld      a, (hl)
        sub     '0'
        cp      10
        jr      nc, .end
        ld      c, a
        ld      d, b
        ld      e, 10
        mul     d, e
        ld      a, d
        or      a
        jr      nz, bad_word
        ld      a, e
        add     a, c
        jr      c, bad_word
        ld      b, a
        inc     hl
        jr      .digit
.end:
        ld      a, (hl)
        call    is_delim
        ld      a, b
        ret     z
bad_word:
        jp      error

; fcb = the file name at HL, which must be there and have no wildcard. HL =
; the character after it.
get_one_name:
        call    get_name
        jr      z, bad_word
        push    hl
        ld      hl, fcb+1
        ld      bc, 11
        ld      a, '?'
        cpir
        pop     hl
        ret     nz
        jr      bad_word

; fcb = the file name at HL, wildcards allowed. HL = the character after it. Z
; if there is no name.
get_name:
        call    skip_spaces
        ld      (word_ptr), hl
        ld      de, fcb
        call    parse_fcb
        cp      ':'
        jr      z, bad_word                 ; "Q:X", or "AB:X": no such drive
        ld      a, (fcb+1)
        cp      ' '
        ret

; The FCB at DE = the next argument of a program at HL, blank when there is
; none. The delimiters before the argument are skipped.
next_name:
        ld      a, (hl)
        or      a
        jr      z, parse_fcb
        call    is_delim
        jr      nz, parse_fcb
        inc     hl
        jr      next_name

; Parse "d:name.typ" at HL into the 36-byte FCB at DE: the drive byte, 0 when
; no drive A to P is given, then the name and type padded with spaces, "*" as
; "?" to the end of its field, and 0 in the rest. Characters past 8 and 3 are
; dropped. HL = the delimiter after it, and A = that.
parse_fcb:
        push    de
        push    hl
        ld      h, d
        ld      l, e
        ld      (hl), 0
        inc     de
        ld      bc, 35
        ldir
        pop     hl
        pop     de
        inc     hl                          ; A drive?
        ld      a, (hl)
        dec     hl
        cp      ':'
        jr      nz, .name
        ld      a, (hl)
        sub     'A'
        cp      16
        jr      nc, .name
        inc     a
        ld      (de), a
        inc     hl
        inc     hl
.name:
        inc     de
        ld      b, 8
        call    .field
        ld      b, 3
        cp      '.'
        jr      nz, .pad                    ; No type: spaces
        inc     hl
; One field of B characters at DE from the text at HL. Returns DE = the end of
; the field, HL = the delimiter that ended it, and A = that.
.field:
        ld      a, (hl)
        cp      '*'
        jr      z, .star
        call    is_delim
        jr      z, .pad
        ld      (de), a
        inc     de
        inc     hl
        djnz    .field
        jr      .rest
.star:
        ld      a, '?'
.fill:
        ld      (de), a
        inc     de
        djnz    .fill
.rest:
        ld      a, (hl)                     ; To the end of the word
        call    is_delim
        ret     z
        inc     hl
        jr      .rest
.pad:
        ld      a, ' '
        ld      (de), a
        inc     de
        djnz    .pad
        ld      a, (hl)
        ret

;-----------------------------------------------------------------------------
; The submit file
;-----------------------------------------------------------------------------
; SUBMIT writes $$$.SUB on the current drive for the current user: a record
; for each line, the last line first, with the line's length and then its
; text. The CCP takes the last record that is not used, marks it used with a
; length of $FF, and erases the file when it takes record 0. The marks are in
; the file, so it goes on after a warm boot has loaded the CCP again. The CCP
; looks for the file when it is entered; sub_fcb's drive byte and sub_user
; keep where it is, so a line may select another drive or user.

; sub_fcb = $$$.SUB on the current drive for the current user, if it is there
sub_find:
        call    get_user
        ld      (sub_user), a
        call    get_drive
        inc     a
        ld      (sub_fcb), a
        call    sub_open
        ret     nz
        xor     a
        ld      (sub_fcb), a
        ret

; Take the next line of $$$.SUB into the command line buffer. Carry set if
; there is none. The DMA address must be TBUFF_A.
sub_next:
        ld      a, (sub_fcb)
        or      a
        scf
        ret     z
        call    get_user
        push    af
        ld      a, (sub_user)
        call    set_user
        call    sub_open
        jr      z, .ended
        ld      c, 35                       ; r0-r2 = records in the file
        call    sub_call
        ld      hl, (sub_fcb+33)
.record:
        ld      a, h
        or      l
        jr      z, .ended                   ; Every record is used
        dec     hl
        ld      (sub_fcb+33), hl
        push    hl
        ld      c, 33
        call    sub_call
        pop     hl
        or      a
        jr      nz, .ended
        ld      a, (TBUFF_A)
        inc     a
        jr      z, .record                  ; A used one
        dec     a
        cp      LINE_MAX+1
        jr      c, .take
        ld      a, LINE_MAX
.take:
        push    hl
        ld      hl, TBUFF_A
        ld      (hl), a
        ld      c, a
        ld      b, 0
        inc     bc
        ld      de, CBUFF
        ldir
        xor     a
        ld      (de), a                     ; The 0 after the text
        pop     hl
        ld      a, h
        or      l
        jr      z, .last
        ld      a, $FF
        ld      (TBUFF_A), a
        ld      c, 34                       ; Mark the record used
        call    sub_call
        ld      c, 16
        call    sub_call
        jr      .done
.last:
        call    sub_erase
.done:
        pop     af
        call    set_user
        or      a
        ret
.ended:
        call    sub_erase
        pop     af
        call    set_user
        scf
        ret

; Erase $$$.SUB, if one is running
sub_kill:
        ld      a, (sub_fcb)
        or      a
        ret     z
        call    get_user
        push    af
        ld      a, (sub_user)
        call    set_user
        call    sub_erase
        pop     af
        jp      set_user

; Erase $$$.SUB, which has ended
sub_erase:
        ld      c, 19
        call    sub_call
        xor     a
        ld      (sub_fcb), a
        ret

; Open $$$.SUB. Z if there is none.
sub_open:
        xor     a
        ld      (sub_fcb+12), a             ; ex
        ld      c, 15
        call    sub_call
        inc     a
        ret

; BDOS function C on sub_fcb
sub_call:
        ld      de, sub_fcb
        jp      BDOS

;-----------------------------------------------------------------------------
; The console
;-----------------------------------------------------------------------------

; A = the current drive, 0 for A:
get_drive:
        ld      c, 25
        jp      BDOS

; The prompt on a new line: the drive, the user and the character A. The user
; and drive go to USERDRIVE_A too, where the warm boot and programs find them.
show_prompt:
        push    af
        call    crlf
        call    get_user
        push    af
        swapnib
        ld      hl, USERDRIVE_A
        ld      (hl), a
        call    get_drive
        ld      hl, USERDRIVE_A
        or      (hl)
        ld      (hl), a
        and     $0F
        add     a, 'A'
        call    putc
        pop     af
        cp      10
        jr      c, .unit
        sub     10
        push    af
        ld      a, '1'
        call    putc
        pop     af
.unit:
        add     a, '0'
        call    putc
        pop     af
        jp      putc

; List the files that match fcb, system files only when list_system is $80. NZ
; if it listed any; carry set if ^C or ESC stopped it.
list_files:
        xor     a
        ld      (list_count), a
        ld      c, 17                       ; With ex 0, one entry for each file, at TBUFF_A
.next:
        call    fcb_call
        inc     a
        jr      z, .end
        ld      hl, list_system
        ld      a, (TBUFF_A+10)             ; Bit 7: the system attribute
        and     $80
        cp      (hl)
        jr      z, .show
        jr      nc, .more                   ; A system file, and they are not wanted
.show:
        ld      hl, list_count
        ld      a, (hl)
        inc     (hl)
        or      a
        jr      z, .line
        cp      DIR_COLUMNS
        jr      nz, .name
.line:
        ld      (hl), 1
        call    crlf                        ; A new line starts with the drive
        ld      a, (fcb)
        or      a
        jr      nz, .drive
        call    get_drive
        inc     a
.drive:
        add     a, 'A'-1
        call    putc
.name:
        ld      hl, msg_separator
        call    print_text
        ld      hl, TBUFF_A+1
        ld      b, 8
        call    .field
        ld      a, '.'
        call    putc
        ld      b, 3
        call    .field
        call    poll_key
        jr      c, .stop
.more:
        ld      c, 18
        jr      .next
.stop:
        ld      de, msg_break
        call    print
        or      1                           ; NZ
        scf
        ret
.end:
        ld      a, (list_count)
        or      a
        ret
.field:
        ld      a, (hl)
        and     $7F
        call    putc
        inc     hl
        djnz    .field
        ret

; Print the text at HL, up to its 0
print_text:
        ld      a, (hl)
        or      a
        ret     z
        call    putc
        inc     hl
        jr      print_text

crlf:
        ld      a, KERNEL_KEYBOARD.CR
        call    putc
        ld      a, KERNEL_KEYBOARD.LF
; Print A. Keeps A, BC, DE, HL.
putc:
        push    hl
        push    de
        push    bc
        push    af
        ld      e, a
        ld      c, 2
        call    BDOS
        pop     af
        pop     bc
        pop     de
        pop     hl
        ret

; Take a key if one is waiting. Z and no carry if there is none, else NZ, and
; carry set if it is ^C or ESC. Keeps BC, DE, HL.
poll_key:
        push    hl
        push    de
        push    bc
        ld      e, $FF
        ld      c, 6
        call    BDOS
        pop     bc
        pop     de
        pop     hl
        or      a
        ret     z
        cp      KERNEL_KEYBOARD.CTR_C
        jr      z, .stop
        cp      KERNEL_KEYBOARD.ESC
        jr      z, .stop
        or      a
        ret
.stop:
        or      a
        scf
        ret

;-----------------------------------------------------------------------------
; Data
;-----------------------------------------------------------------------------
msg_no_files:   db      "No Files$"
msg_all:        db      "All (Y/N)?$"
msg_exists:     db      "File Exists$"
msg_no_space:   db      "No Space$"
msg_bad_load:   db      "Bad Load$"
msg_break:      db      "BREAK$"
msg_cls:        db      KERNEL_KEYBOARD.ESC, "[H", KERNEL_KEYBOARD.ESC, "[J$"
msg_separator:  db      " : ", 0

list_system:    db      0                   ; $80 to list system files too
list_count:     db      0                   ; Names on this line of DIR, 0 before the first
type_page:      db      0                   ; Lines to a page, 0 for LIST
type_lines:     db      0                   ; Lines left on this one
list_column:    db      0                   ; Column of the line LIST is on
word_ptr:       dw      0                   ; The word error shows
tail_ptr:       dw      0                   ; The command line after a program's name
sub_user:       db      0                   ; The user $$$.SUB is in
sub_fcb:        db      0, "$$$     SUB"    ; Drive byte 0: no submit file runs
                ds      24, 0
fcb:            ds      32, 0
.cr:            ds      4, 0

stack           EQU     BDOS_A              ; The stack has the room up to the BDOS

        ENDMODULE
ccp_end:
        DISPLAY "ccp END\t:\t",/H,$

;-----------------------------------------------------------------------------
; -- Report size, export memory as binary
;-----------------------------------------------------------------------------
ccpBinSz        EQU     ccp_end-ccp_start
        DISPLAY "ccp LEN\t:\t",/D,ccpBinSz,"B, ",/D,BDOS_A-ccp_end,"B left for its stack"

        ASSERT  ccp_end+CCP.STACK_MIN <= BDOS_A
        ASSERT  CCP.ENTRY == CCP_RUN_A      ; The BIOS enters here at cold boot to run a line
        ASSERT  CCP.ENTRY+3 == CCP_PROMPT_A ; and here otherwise
        ASSERT  CCP.CBUFF == CCP_CBUFF_A    ; The kernel writes the line's length here
        ASSERT  CCP.CIBUFF == CCP_CIBUFF_A  ; and its text here
        ASSERT  CCP_CMD_MAX <= CCP.LINE_MAX ; The line and its 0 fit the buffer
        SAVEBIN "../build/CCP.COM",ccp_start,ccpBinSz

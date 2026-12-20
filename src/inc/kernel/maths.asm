;-----------------------------------------------------------------------------
; -- DPM 32-bit arithmetic
; 
; © D. 'Xalior' Rimron-Soutter, license: https://opensource.org/license/mit
;
; A CP/M 2.2 Emulator for the Next - plays nice with BASIC, provides a FCB based
; filesystem layer emulator to allow limited access on FAT32 formatted drives.
;
;-----------------------------------------------------------------------------
    MODULE KERNEL_MATHS
; 32-bit arithmetic on BCDE, B the high byte


;
; BCDE = BCDE * 128, modulo 2^32. Each byte moves up one place and right one
; bit, the bit that falls out going into the byte below. Dirties AF
mul_bcde_by_128:
        srl     b                           ; Only bit 24 stays, through carry
        ld      a, c
        rra
        ld      b, a
        ld      a, d
        rra
        ld      c, a
        ld      a, e
        rra
        ld      d, a
        ld      a, 0
        rra
        ld      e, a
        ret

;
; BCDE = BCDE + 1. Dirties AF
inc_bcde:
        inc     de
        ld      a, d
        or      e
        ret     nz
        inc     bc                          ; DE wrapped to 0
        ret

    ENDMODULE

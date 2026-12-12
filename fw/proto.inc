; Обмен с ПК: кадр 0xAA | TYPE | LEN | DATA | CRC8.

; ---------------------------------------------------------------- приём
; Забирает все принятые байты из FIFO UART. Незаконченный кадр сбрасывается через 50 мс тишины
; (проверка — и перед каждым новым байтом, и когда байтов нет).
uart_poll:
        PUSH LR
up_loop:
        LI   R2, UART
        LW   R1, 1(R2)              ; STATUS
        LDI  R3, 1
        AND  R1, R1, R3             ; RX_AVAIL
        CMPI R1, 0
        BEQ  up_tmo
        LW   R1, 0(R2)              ; байт из FIFO
        LI   R2, SYS
        LW   R3, 2(R2)              ; сейчас, мс
        LW   R4, V_RX_MS(R0)
        SW   R3, V_RX_MS(R0)        ; время последнего байта
        SUB  R4, R3, R4
        LDI  R5, 50
        CMP  R4, R5
        BLTU up_byte
        SW   R0, V_RX_STATE(R0)     ; пауза > 50 мс: незаконченный кадр отбрасываем
up_byte:
        CALL rx_byte
        B    up_loop
up_tmo: LW   R1, V_RX_STATE(R0)
        CMPI R1, 0
        BEQ  up_ret
        LI   R2, SYS
        LW   R3, 2(R2)
        LW   R4, V_RX_MS(R0)
        SUB  R3, R3, R4
        LDI  R4, 50
        CMP  R3, R4
        BLTU up_ret
        SW   R0, V_RX_STATE(R0)
up_ret: POP  LR
        RET

; Автомат разбора кадра. R1 = очередной байт.
; Состояния: 0 — ждём 0xAA, 1 — TYPE, 2 — LEN, 3 — данные, 4 — CRC.
rx_byte:
        PUSH LR
        LW   R2, V_RX_STATE(R0)
        CMPI R2, 1
        BEQ  rb_type
        CMPI R2, 2
        BEQ  rb_len
        CMPI R2, 3
        BEQ  rb_data
        CMPI R2, 4
        BEQ  rb_crc
        LDI  R3, SYNC
        CMP  R1, R3
        BNE  rb_ret
        LDI  R2, 1
        B    rb_set
rb_type:
        SW   R1, V_RX_TYPE(R0)
        LDI  R2, 2
        B    rb_set
rb_len: SW   R1, V_RX_LEN(R0)
        SW   R0, V_RX_CNT(R0)
        LDI  R2, 4                  ; пустой кадр -> сразу CRC
        CMPI R1, 0
        BEQ  rb_set
        LDI  R2, 3
        B    rb_set
rb_data:
        LW   R3, V_RX_CNT(R0)
        LDI  R4, RXBUF_SIZE
        CMP  R3, R4
        BGEU rb_skip                ; лишние байты не храним (кадр будет отклонён по длине)
        LDI  R4, RXBUF
        ADD  R4, R4, R3
        SW   R1, 0(R4)
rb_skip:
        INC  R3
        SW   R3, V_RX_CNT(R0)
        LW   R4, V_RX_LEN(R0)
        CMP  R3, R4
        BNE  rb_ret
        LDI  R2, 4
        B    rb_set
rb_crc: SW   R1, V_RX_CRC(R0)
        SW   R0, V_RX_STATE(R0)
        CALL handle_frame
        B    rb_ret
rb_set: SW   R2, V_RX_STATE(R0)
rb_ret: POP  LR
        RET

; Проверка и выполнение принятой команды.
handle_frame:
        PUSH LR
        LW   R1, V_RX_TYPE(R0)
        LDI  R2, CMD_BOOT           ; кадры загрузчика обрабатывает аппаратура
        CMP  R1, R2
        BGEU hf_ret
        LW   R2, V_RX_LEN(R0)
        LDI  R3, RXBUF_SIZE + 1
        CMP  R2, R3
        BGEU hf_badlen
        ; CRC по TYPE, LEN и данным — аппаратным вычислителем CRC-8
        LI   R4, CRC
        SW   R0, 0(R4)
        SW   R1, 1(R4)
        SW   R2, 1(R4)
        LDI  R3, RXBUF
hf_cl:  CMPI R2, 0
        BEQ  hf_cchk
        LW   R5, 0(R3)
        SW   R5, 1(R4)
        INC  R3
        DEC  R2
        B    hf_cl
hf_cchk:
        LW   R5, 2(R4)
        LW   R3, V_RX_CRC(R0)
        CMP  R5, R3
        BEQ  hf_disp
        LDI  R2, ST_BAD_CRC
        B    hf_ack
hf_disp:                            ; R1 = тип, R2 = длина
        LW   R2, V_RX_LEN(R0)
        CMPI R1, CMD_PING
        BEQ  c_ping
        CMPI R1, CMD_GET_DATA
        BEQ  c_get
        CMPI R1, CMD_SET_PAR
        BEQ  c_setp
        CMPI R1, CMD_GET_PAR
        BEQ  c_getp
        CMPI R1, CMD_SET_MODE
        BEQ  c_mode
        CMPI R1, CMD_SET_LOAD
        BEQ  c_load
        CMPI R1, CMD_STREAM
        BEQ  c_strm
        LDI  R2, ST_UNKNOWN
        B    hf_ack

c_ping: CMPI R2, 0
        BNE  hf_badlen
        CALL send_hello
        B    hf_ret

c_get:  CMPI R2, 0
        BNE  hf_badlen
        CALL send_data
        B    hf_ret

c_setp: CMPI R2, 10
        BNE  hf_badlen
        LDI  R3, RXBUF              ; 5 полей по 16 бит -> V_T_ON..V_PERIOD
        LDI  R4, V_T_ON
        LDI  R5, 5
c_sp_l: CALL get16
        SW   R1, 0(R4)
        INC  R4
        DEC  R5
        CMPI R5, 0
        BNE  c_sp_l
        CALL lcd_update
        LDI  R1, CMD_SET_PAR
        LDI  R2, ST_OK
        B    hf_ack

c_getp: CMPI R2, 0
        BNE  hf_badlen
        CALL send_params
        B    hf_ret

c_mode: CMPI R2, 1
        BNE  hf_badlen
        LDI  R3, RXBUF
        LW   R3, 0(R3)
        CALL to_bool
        SW   R3, V_MODE(R0)
        CALL apply_load
        CALL lcd_update
        LDI  R1, CMD_SET_MODE
        LDI  R2, ST_OK
        B    hf_ack

c_load: CMPI R2, 2
        BNE  hf_badlen
        LW   R3, V_MODE(R0)
        CMPI R3, 0
        BNE  c_l_ok
        LDI  R2, ST_DENIED          ; в авторежиме нагрузкой управляет прошивка
        B    hf_ack
c_l_ok: LDI  R3, RXBUF
        LW   R3, 0(R3)
        CALL to_bool
        SW   R3, V_MAN_ON(R0)
        LDI  R3, RXBUF
        LW   R3, 1(R3)
        SW   R3, V_MAN_PWM(R0)
        CALL apply_load
        CALL lcd_update
        LDI  R1, CMD_SET_LOAD
        LDI  R2, ST_OK
        B    hf_ack

c_strm: CMPI R2, 1
        BNE  hf_badlen
        LDI  R3, RXBUF
        LW   R3, 0(R3)
        CALL to_bool
        SW   R3, V_STREAM(R0)
        LDI  R1, CMD_STREAM
        LDI  R2, ST_OK
        B    hf_ack

hf_badlen:
        LW   R1, V_RX_TYPE(R0)
        LDI  R2, ST_BAD_LEN
hf_ack: CALL send_ack
hf_ret: POP  LR
        RET

; R3 = (R3 != 0). Флаги не сохраняет.
to_bool:
        CMPI R3, 0
        BEQ  tb_ret
        LDI  R3, 1
tb_ret: RET

; get16: R1 = 16-битное значение (старший байт первым) из [R3], R3 += 2. Портит R2.
get16:  LW   R1, 0(R3)
        LDI  R2, 8
        SLL  R1, R1, R2
        LW   R2, 1(R3)
        OR   R1, R1, R2
        ADDI R3, R3, 2
        RET

; ---------------------------------------------------------------- передача
; putc: R1 = байт -> FIFO передачи (ждёт, пока FIFO полон). Портит R4, R5.
putc:   LI   R4, UART
        LW   R4, 1(R4)
        LDI  R5, 2                  ; TX_FULL
        AND  R4, R4, R5
        CMPI R4, 0
        BNE  putc
        LI   R4, UART
        SW   R1, 0(R4)
        RET

; putc_crc: передать байт и учесть его в CRC. Портит R4, R5.
putc_crc:
        LI   R4, CRC
        SW   R1, 1(R4)
        B    putc

; put16: R1 = значение -> [R3] старший байт, [R3+1] младший, R3 += 2. Портит R4, R5.
put16:  LDI  R5, 8
        SRL  R4, R1, R5
        SW   R4, 0(R3)
        LDI  R5, 0xFF
        AND  R4, R1, R5
        SW   R4, 1(R3)
        ADDI R3, R3, 2
        RET

; send_frame: R1 = тип, R2 = длина, данные в TXBUF. Портит R1–R5.
send_frame:
        PUSH LR
        MOV  R3, R1
        LI   R4, CRC
        SW   R0, 0(R4)              ; CRC = 0
        LDI  R1, SYNC
        CALL putc
        MOV  R1, R3
        CALL putc_crc
        MOV  R1, R2
        CALL putc_crc
        LDI  R3, TXBUF
sf_l:   CMPI R2, 0
        BEQ  sf_end
        LW   R1, 0(R3)
        CALL putc_crc
        INC  R3
        DEC  R2
        B    sf_l
sf_end: LI   R4, CRC
        LW   R1, 2(R4)
        CALL putc
        POP  LR
        RET

send_hello:
        LDI  R3, TXBUF
        LDI  R1, FW_VERSION
        SW   R1, 0(R3)
        LDI  R1, HW_ID
        SW   R1, 1(R3)
        LDI  R1, MSG_HELLO
        LDI  R2, 2
        B    send_frame

; send_ack: R1 = команда, R2 = статус.
send_ack:
        LDI  R3, TXBUF
        SW   R1, 0(R3)
        SW   R2, 1(R3)
        LDI  R1, MSG_ACK
        LDI  R2, 2
        B    send_frame

; send_event: R1 = код события, R2 = значение — «команда приёмнику» о пересечении порога.
send_event:
        PUSH LR
        LDI  R3, TXBUF
        SW   R1, 0(R3)
        INC  R3
        MOV  R1, R2
        CALL put16
        POP  LR
        LDI  R1, MSG_EVENT
        LDI  R2, 3
        B    send_frame

send_data:
        PUSH LR
        LDI  R3, TXBUF
        LW   R1, V_SEQ(R0)
        SW   R1, 0(R3)
        INC  R1
        LDI  R2, 0xFF
        AND  R1, R1, R2
        SW   R1, V_SEQ(R0)
        INC  R3
        LW   R1, V_T(R0)
        CALL put16
        LW   R1, V_P(R0)
        CALL put16
        CALL get_flags
        SW   R1, 0(R3)
        LW   R1, V_PWM(R0)
        SW   R1, 1(R3)
        POP  LR
        LDI  R1, MSG_DATA
        LDI  R2, 7
        B    send_frame

send_params:
        PUSH LR
        LDI  R3, TXBUF
        LDI  R2, V_T_ON
sp_l:   LW   R1, 0(R2)
        CALL put16
        INC  R2
        CMPI R2, V_PERIOD + 1
        BNE  sp_l
        LW   R1, V_MODE(R0)
        SW   R1, 0(R3)
        POP  LR
        LDI  R1, MSG_PARAMS
        LDI  R2, 11
        B    send_frame

; get_flags: R1 = байт флагов DATA. Портит R2.
get_flags:
        LW   R1, V_SENS_ERR(R0)
        ADD  R1, R1, R1
        LW   R2, V_STREAM(R0)
        OR   R1, R1, R2
        ADD  R1, R1, R1
        LW   R2, V_MODE(R0)
        OR   R1, R1, R2
        ADD  R1, R1, R1
        LW   R2, V_ALARM_P(R0)
        OR   R1, R1, R2
        ADD  R1, R1, R1
        LW   R2, V_ALARM_T(R0)
        OR   R1, R1, R2
        ADD  R1, R1, R1
        LW   R2, V_LOAD_ON(R0)
        OR   R1, R1, R2
        RET

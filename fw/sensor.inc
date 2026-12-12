; Работа с BMP280 (или BME280) через контроллер I2C.

; Инициализация датчика: поиск адреса (0x76, затем 0x77) и проверка ID,
; калибровка -> вычислитель, настройка режима.
sensor_init:
        PUSH LR
        LDI  R1, BMP_W76            ; SDO = GND — адрес 0x76
        CALL si_id
        CMPI R1, 0
        BEQ  si_found
        LDI  R1, BMP_W77            ; SDO = VCC — адрес 0x77
        CALL si_id
        CMPI R1, 0
        BNE  si_err
si_found:
        LDI  R1, 0x88               ; 24 байта калибровки сразу в вычислитель
        LDI  R2, 24
        LI   R3, COMP
        CALL i2c_read
        CMPI R1, 0
        BNE  si_err
        LDI  R1, 0xF5               ; config: t_sb = 125 мс, фильтр x4
        LDI  R3, 0x48
        CALL i2c_write_reg
        CMPI R1, 0
        BNE  si_err
        LDI  R1, 0xF4               ; ctrl_meas: osrs_t x1, osrs_p x4, нормальный режим
        LDI  R3, 0x2F
        CALL i2c_write_reg
        CMPI R1, 0
        BNE  si_err
        SW   R0, V_SENS_ERR(R0)
        POP  LR
        RET
si_err: CALL sensor_fail
        POP  LR
        RET

; si_id: R1 = адрес датчика + запись. Запоминает адрес и читает ID.
; Возвращает R1 = 0, если это BMP280 (0x58) или BME280 (0x60). Портит R1–R5.
si_id:
        PUSH LR
        SW   R1, V_BMP_ADDR(R0)
        LDI  R1, 0xD0               ; регистр ID
        LDI  R2, 1
        LDI  R3, V_TMP
        CALL i2c_read
        CMPI R1, 0
        BNE  sid_ret
        LW   R2, V_TMP(R0)
        LDI  R3, ID_BMP280
        CMP  R2, R3
        BEQ  sid_ret                ; R1 = 0
        LDI  R3, ID_BME280
        CMP  R2, R3
        BEQ  sid_ret
        LDI  R1, 1                  ; ответил чужой чип (или SDA замкнута на GND)
sid_ret:
        POP  LR
        RET

; Ошибка датчика: флаг и (однократно) EVENT 5.
sensor_fail:
        LW   R1, V_SENS_ERR(R0)
        CMPI R1, 0
        BNE  sfl_ret
        LDI  R1, 1
        SW   R1, V_SENS_ERR(R0)
        LDI  R1, EV_SENSOR
        LDI  R2, 0
        JMP  send_event             ; хвостовой вызов (далеко для B)
sfl_ret:
        RET

; i2c_op: R1 = (команда << 8) | байт. Ждёт окончания операции (с тайм-аутом).
; Возвращает R1 = STATUS (бит 1 = NACK; 3 = тайм-аут). Портит R4, R5.
i2c_op:
        LI   R4, I2C
        SW   R1, 0(R4)
        LDI  R5, 0                  ; тайм-аут: 65536 проверок
io_w:   LI   R4, I2C
        LW   R1, 1(R4)
        LDI  R4, 1
        AND  R4, R1, R4
        CMPI R4, 0
        BEQ  io_ret
        DEC  R5
        CMPI R5, 0
        BNE  io_w
        LDI  R1, 3
io_ret: RET

; i2c_wr: R1 = байт -> WRITE. Возвращает R1 = 0 при подтверждении (ACK). Портит R4, R5.
i2c_wr:
        PUSH LR
        LHI  R1, 3                  ; команда WRITE в старшем байте
        CALL i2c_op
        LDI  R5, 2
        AND  R1, R1, R5
        POP  LR
        RET

; i2c_read: R1 = регистр, R2 = число байт (>= 1), R3 = адрес приёмника на шине.
; Возвращает R1 = 0 при успехе. Портит R1–R5.
i2c_read:
        PUSH LR
        PUSH R1
        LI   R1, 0x0100             ; START
        CALL i2c_op
        LW   R1, V_BMP_ADDR(R0)     ; адрес + запись
        CALL i2c_wr
        POP  R4                     ; номер регистра
        CMPI R1, 0
        BNE  ir_stop
        MOV  R1, R4
        CALL i2c_wr
        CMPI R1, 0
        BNE  ir_stop
        LI   R1, 0x0100             ; повторный START
        CALL i2c_op
        LW   R1, V_BMP_ADDR(R0)     ; адрес + чтение
        INC  R1
        CALL i2c_wr
        CMPI R1, 0
        BNE  ir_stop
ir_loop:
        LI   R1, 0x0400             ; READ + ACK
        CMPI R2, 1
        BNE  ir_rd
        LI   R1, 0x0500             ; последний байт: READ + NACK
ir_rd:  CALL i2c_op
        LI   R4, I2C
        LW   R1, 2(R4)              ; RXDATA
        SW   R1, 0(R3)
        INC  R3
        DEC  R2
        CMPI R2, 0
        BNE  ir_loop
        LDI  R1, 0
ir_stop:                            ; общий выход: STOP, сохранить код ошибки
        PUSH R1
        LI   R1, 0x0200
        CALL i2c_op
        POP  R1
        POP  LR
        RET

; i2c_write_reg: R1 = регистр, R3 = значение. Возвращает R1 = 0 при успехе. Портит R1–R5.
i2c_write_reg:
        PUSH LR
        PUSH R1
        LI   R1, 0x0100             ; START
        CALL i2c_op
        LW   R1, V_BMP_ADDR(R0)     ; адрес + запись
        CALL i2c_wr
        POP  R4
        CMPI R1, 0
        BNE  ir_stop
        MOV  R1, R4
        CALL i2c_wr
        CMPI R1, 0
        BNE  ir_stop
        MOV  R1, R3
        CALL i2c_wr
        B    ir_stop

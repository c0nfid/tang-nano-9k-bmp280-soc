// Аппаратный загрузчик прошивки по UART.
// Разбирает все кадры 0xAA TYPE LEN PAYLOAD CRC8 из общего потока байтов,
// действует только по BOOT_BEGIN (0xF0), BOOT_DATA (0xF1), BOOT_END (0xF2).
//   BOOT_BEGIN (LEN = 0, верная CRC)      → cpu_hold = 1, boot_error = 0
//   BOOT_DATA  (только при cpu_hold = 1)  → addr(u16), слова u16 (старший байт первым)
//                                           пишутся в imem по мере приёма
//   BOOT_END   (LEN = 0, верная CRC)      → cpu_hold = 0, если boot_error = 0
// При cpu_hold = 1 ошибкой считается любой сбой потока: неверная CRC любого кадра,
// нечётная или меньше 2 длина BOOT_DATA, обрыв кадра по паузе, байт вне кадра (не 0xAA).
// Пауза между байтами больше 20 мс сбрасывает разбор кадра.
module uart_loader #(
    parameter CLK_HZ  = 27_000_000,
    parameter IMEM_AW = 11
) (
    input  wire               clk,
    input  wire               rst,          // только сброс по питанию/кнопке
    input  wire [7:0]         rx_data,
    input  wire               rx_valid,
    output reg                cpu_hold,
    output reg  [IMEM_AW-1:0] imem_waddr,
    output reg  [15:0]        imem_wdata,
    output reg                imem_we,
    output reg                boot_error,
    output wire [1:0]         state         // 0 — нет загрузки, 1 — загрузка, 2 — ошибка
);
    localparam [7:0] SYNC_BYTE = 8'hAA,
                     T_BEGIN   = 8'hF0,
                     T_DATA    = 8'hF1,
                     T_END     = 8'hF2;

    localparam integer  TIMEOUT   = CLK_HZ / 50;          // 20 мс в тактах
    localparam integer  TW        = $clog2(TIMEOUT + 1);

    localparam [2:0] P_SYNC = 3'd0,   // ждём 0xAA
                     P_TYPE = 3'd1,
                     P_LEN  = 3'd2,
                     P_PAY  = 3'd3,
                     P_CRC  = 3'd4;

    reg [2:0]         p_st;
    reg [7:0]         f_type;
    reg [7:0]         f_len;
    reg [7:0]         idx;       // номер байта в PAYLOAD
    reg [7:0]         crc;       // CRC по TYPE, LEN, PAYLOAD
    reg [7:0]         hi_byte;   // старший байт адреса / слова
    reg [IMEM_AW-1:0] wptr;      // адрес следующего слова
    reg [TW-1:0]      gap_cnt;   // тактов с последнего байта

    wire [7:0] crc_next;
    crc8_byte u_crc (
        .crc_in  (crc),
        .data    (rx_data),
        .crc_out (crc_next)
    );

    wire [15:0] word     = {hi_byte, rx_data};
    wire        len_ok   = (f_len != 8'd0) && !f_len[0];      // 2 + 2N
    wire        data_act = cpu_hold && (f_type == T_DATA) && len_ok;
    wire        timeout  = (gap_cnt == TIMEOUT[TW-1:0]);

    assign state = boot_error ? 2'd2 : (cpu_hold ? 2'd1 : 2'd0);

    always @(posedge clk) begin
        if (rst) begin
            p_st       <= P_SYNC;
            f_type     <= 8'h00;
            f_len      <= 8'h00;
            idx        <= 8'h00;
            crc        <= 8'h00;
            hi_byte    <= 8'h00;
            wptr       <= {IMEM_AW{1'b0}};
            gap_cnt    <= {TW{1'b0}};
            cpu_hold   <= 1'b0;
            boot_error <= 1'b0;
            imem_we    <= 1'b0;
            imem_waddr <= {IMEM_AW{1'b0}};
            imem_wdata <= 16'h0000;
        end else begin
            imem_we <= 1'b0;

            if (rx_valid)
                gap_cnt <= {TW{1'b0}};
            else if (!timeout)
                gap_cnt <= gap_cnt + 1'b1;

            if (rx_valid) begin
                case (p_st)
                P_SYNC:
                    if (rx_data == SYNC_BYTE) begin
                        crc  <= 8'h00;
                        p_st <= P_TYPE;
                    end else if (cpu_hold)
                        boot_error <= 1'b1;            // мусор между кадрами при загрузке
                P_TYPE: begin
                    f_type <= rx_data;
                    crc    <= crc_next;
                    p_st   <= P_LEN;
                end
                P_LEN: begin
                    f_len <= rx_data;
                    crc   <= crc_next;
                    idx   <= 8'h00;
                    p_st  <= (rx_data == 8'h00) ? P_CRC : P_PAY;
                end
                P_PAY: begin
                    crc <= crc_next;
                    idx <= idx + 1'b1;
                    if (idx == f_len - 8'd1)
                        p_st <= P_CRC;
                    if (data_act) begin
                        if (!idx[0])
                            hi_byte <= rx_data;        // байты 0, 2, 4...: старшие
                        else if (idx == 8'd1)
                            wptr <= word[IMEM_AW-1:0]; // адрес загрузки (по модулю размера imem)
                        else begin                     // слово собрано — пишем
                            imem_we    <= 1'b1;
                            imem_waddr <= wptr;
                            imem_wdata <= word;
                            wptr       <= wptr + 1'b1;
                        end
                    end
                end
                default: begin // P_CRC
                    p_st <= P_SYNC;
                    if (rx_data == crc) begin
                        case (f_type)
                        T_BEGIN:
                            if (f_len == 8'd0) begin
                                cpu_hold   <= 1'b1;
                                boot_error <= 1'b0;
                            end
                        T_DATA:
                            if (cpu_hold && !len_ok)
                                boot_error <= 1'b1;
                        T_END:
                            if (f_len == 8'd0 && cpu_hold && !boot_error)
                                cpu_hold <= 1'b0;
                        default: ;
                        endcase
                    end else if (cpu_hold)
                        boot_error <= 1'b1;            // неверная CRC при загрузке
                end
                endcase
            end else if (timeout && p_st != P_SYNC) begin
                p_st <= P_SYNC;                         // кадр оборвался
                if (cpu_hold)
                    boot_error <= 1'b1;
            end
        end
    end
endmodule

// Процессорное ядро RISC16 — собственная упрощённая RISC-архитектура.
// 16-битные данные и команды, 8 регистров (R0 = 0), гарвардская архитектура.
// Многотактное, без конвейера: FETCH -> EXEC -> (MEM для LW) -> FETCH.
module cpu_risc16 #(
    parameter IMEM_AW = 11                  // разрядность адреса памяти команд (2048 слов)
) (
    input  wire               clk,
    input  wire               rst,
    // память команд: синхронное чтение, данные приходят через такт после адреса
    output wire [IMEM_AW-1:0] imem_addr,
    input  wire [15:0]        imem_data,
    // шина периферии и ОЗУ данных
    output wire [15:0]        bus_addr,
    output wire [15:0]        bus_wdata,
    output wire               bus_we,
    output wire               bus_re,
    input  wire [15:0]        bus_rdata,
    output wire               halted
);
    // Состояния
    localparam S_FETCH = 2'd0, S_EXEC = 2'd1, S_MEM = 2'd2, S_HALT = 2'd3;

    // Коды операций
    localparam OP_ALU = 4'h0, OP_ADDI = 4'h1, OP_LDI = 4'h2, OP_LHI = 4'h3,
               OP_LW  = 4'h4, OP_SW   = 4'h5, OP_CMP = 4'h6, OP_CMPI = 4'h7,
               OP_BR  = 4'h8, OP_JMP  = 4'h9, OP_JAL = 4'hA, OP_JR   = 4'hB,
               OP_HALT = 4'hF;

    reg [1:0]         state;
    reg [IMEM_AW-1:0] pc;
    reg [15:0]        regs [0:7];
    reg               flag_z, flag_lt, flag_ltu;
    reg [2:0]         mem_rd;               // регистр-приёмник для LW

    // ---------------------------------------------------------------- декодирование
    wire [15:0] ir   = imem_data;           // в состоянии EXEC здесь команда по адресу pc
    wire [3:0]  op   = ir[15:12];
    wire [2:0]  rd   = ir[11:9];
    wire [2:0]  rs1  = ir[8:6];
    wire [2:0]  rs2  = ir[5:3];
    wire [2:0]  fn   = ir[2:0];
    wire [2:0]  cond = ir[11:9];
    wire [15:0] imm6 = {{10{ir[5]}}, ir[5:0]};
    wire [7:0]  imm8 = ir[7:0];
    wire [IMEM_AW-1:0] off9 = {{(IMEM_AW-9){ir[8]}}, ir[8:0]};

    // Чтение регистров (R0 всегда 0)
    wire [15:0] a = (rs1 == 3'd0) ? 16'h0000 : regs[rs1];
    wire [15:0] b = (rs2 == 3'd0) ? 16'h0000 : regs[rs2];
    wire [15:0] d = (rd  == 3'd0) ? 16'h0000 : regs[rd];

    // ---------------------------------------------------------------- АЛУ
    reg [15:0] alu_y;
    always @* begin
        case (fn)
            3'd0: alu_y = a + b;
            3'd1: alu_y = a - b;
            3'd2: alu_y = a & b;
            3'd3: alu_y = a | b;
            3'd4: alu_y = a ^ b;
            3'd5: alu_y = a << b[3:0];
            3'd6: alu_y = a >> b[3:0];
            default: alu_y = $signed(a) >>> b[3:0];
        endcase
    end

    wire [15:0] addr_sum = a + imm6;        // ADDI, адрес LW/SW
    wire [15:0] cmp_b    = (op == OP_CMPI) ? imm6 : b;

    // Условие перехода
    reg taken;
    always @* begin
        case (cond)
            3'd0: taken = 1'b1;             // AL
            3'd1: taken = flag_z;           // EQ
            3'd2: taken = !flag_z;          // NE
            3'd3: taken = flag_lt;          // LT
            3'd4: taken = !flag_lt;         // GE
            3'd5: taken = flag_ltu;         // LTU
            3'd6: taken = !flag_ltu;        // GEU
            default: taken = 1'b0;          // NV
        endcase
    end

    wire [IMEM_AW-1:0] pc_inc = pc + 1'b1;

    // ---------------------------------------------------------------- выходы
    assign imem_addr = pc;
    assign halted    = (state == S_HALT);
    wire   exec      = (state == S_EXEC);
    assign bus_addr  = addr_sum;
    assign bus_wdata = d;
    assign bus_we    = exec && (op == OP_SW);
    assign bus_re    = exec && (op == OP_LW);

    // ---------------------------------------------------------------- такт
    integer i;
    always @(posedge clk) begin
        if (rst) begin
            state    <= S_FETCH;
            pc       <= {IMEM_AW{1'b0}};
            flag_z   <= 1'b0;
            flag_lt  <= 1'b0;
            flag_ltu <= 1'b0;
            mem_rd   <= 3'd0;
            for (i = 0; i < 8; i = i + 1)
                regs[i] <= 16'h0000;
        end else begin
            case (state)
                S_FETCH: state <= S_EXEC;   // память команд защёлкивает ir по адресу pc

                S_EXEC: begin
                    state <= S_FETCH;
                    pc    <= pc_inc;
                    case (op)
                        OP_ALU:  if (rd != 3'd0) regs[rd] <= alu_y;
                        OP_ADDI: if (rd != 3'd0) regs[rd] <= addr_sum;
                        OP_LDI:  if (rd != 3'd0) regs[rd] <= {8'h00, imm8};
                        OP_LHI:  if (rd != 3'd0) regs[rd] <= {imm8, d[7:0]};
                        OP_LW: begin
                            mem_rd <= rd;
                            state  <= S_MEM;
                        end
                        OP_CMP, OP_CMPI: begin
                            flag_z   <= (a == cmp_b);
                            flag_lt  <= ($signed(a) < $signed(cmp_b));
                            flag_ltu <= (a < cmp_b);
                        end
                        OP_BR:   if (taken) pc <= pc_inc + off9;
                        OP_JMP:  pc <= ir[IMEM_AW-1:0];
                        OP_JAL: begin
                            regs[7] <= {{(16-IMEM_AW){1'b0}}, pc_inc};
                            pc      <= ir[IMEM_AW-1:0];
                        end
                        OP_JR:   pc <= a[IMEM_AW-1:0];
                        OP_HALT: begin
                            pc    <= pc;
                            state <= S_HALT;
                        end
                        default: ;          // SW выполняется через шину; резервные коды = NOP
                    endcase
                end

                S_MEM: begin                // данные чтения пришли с шины
                    if (mem_rd != 3'd0) regs[mem_rd] <= bus_rdata;
                    state <= S_FETCH;
                end

                default: state <= S_HALT;   // HALT: стоим до сброса
            endcase
        end
    end
endmodule

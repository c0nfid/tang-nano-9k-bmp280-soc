// ОЗУ данных: 1024 слова по 16 бит на шине ядра (адреса 0x0000–0x03FF).
// Чтение синхронное: данные появляются в такте после адреса, как требует шина.
module dram #(
    parameter AW = 10
) (
    input  wire          clk,
    input  wire          sel,
    input  wire [AW-1:0] addr,
    input  wire          we,
    input  wire [15:0]   wdata,
    output reg  [15:0]   rdata
);
    reg [15:0] mem [0:(1<<AW)-1];

    always @(posedge clk) begin
        if (sel && we)
            mem[addr] <= wdata;
        rdata <= mem[addr];
    end
endmodule

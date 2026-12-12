// Память команд: 2048 слов по 16 бит (блочная память ПЛИС).
// Порт чтения — для ядра, порт записи — для загрузчика по UART.
// Начальное содержимое (прошивка по умолчанию) берётся из INIT_FILE при синтезе.
module imem #(
    parameter AW        = 11,
    parameter INIT_FILE = "fw.hex"
) (
    input  wire          clk,
    input  wire [AW-1:0] raddr,
    output reg  [15:0]   rdata,
    input  wire          we,
    input  wire [AW-1:0] waddr,
    input  wire [15:0]   wdata
);
    reg [15:0] mem [0:(1<<AW)-1];

    initial $readmemh(INIT_FILE, mem);

    always @(posedge clk) begin
        if (we)
            mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule

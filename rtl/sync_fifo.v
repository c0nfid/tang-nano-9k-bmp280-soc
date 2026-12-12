// Синхронное FIFO с выдачей «первое слово сразу» (first-word-fall-through):
// rd_data действительны, пока empty = 0; rd_en извлекает слово.
// Запись в полное FIFO и чтение из пустого игнорируются.
// При full = 1 одновременные wr_en и rd_en: выполняется только чтение.
module sync_fifo #(
    parameter WIDTH = 8,
    parameter DEPTH = 32
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             wr_en,
    input  wire [WIDTH-1:0] wr_data,
    input  wire             rd_en,
    output wire [WIDTH-1:0] rd_data,
    output wire             empty,
    output wire             full
);
    localparam integer  AW    = $clog2(DEPTH);
    localparam integer  LAST  = DEPTH - 1;

    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [AW-1:0]    wr_ptr, rd_ptr;
    reg [AW:0]      count;

    wire do_wr = wr_en && !full;
    wire do_rd = rd_en && !empty;

    assign empty   = (count == {(AW+1){1'b0}});
    assign full    = (count == DEPTH[AW:0]);
    assign rd_data = mem[rd_ptr];

    always @(posedge clk)
        if (do_wr)
            mem[wr_ptr] <= wr_data;

    always @(posedge clk) begin
        if (rst) begin
            wr_ptr <= {AW{1'b0}};
            rd_ptr <= {AW{1'b0}};
            count  <= {(AW+1){1'b0}};
        end else begin
            if (do_wr)
                wr_ptr <= (wr_ptr == LAST[AW-1:0]) ? {AW{1'b0}} : wr_ptr + 1'b1;
            if (do_rd)
                rd_ptr <= (rd_ptr == LAST[AW-1:0]) ? {AW{1'b0}} : rd_ptr + 1'b1;
            if (do_wr && !do_rd)
                count <= count + 1'b1;
            else if (do_rd && !do_wr)
                count <= count - 1'b1;
        end
    end
endmodule

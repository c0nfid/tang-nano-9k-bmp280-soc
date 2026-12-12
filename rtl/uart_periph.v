// UART на шине. FIFO передачи и приёма по FIFO_DEPTH байт.
//   0 DATA   W — байт в FIFO передачи (при полном FIFO теряется)
//   0 DATA   R — извлечь байт из FIFO приёма (пусто → 0); извлечение по тому же фронту
//   1 STATUS R — [0] RX_AVAIL, [1] TX_FULL, [2] TX_IDLE, [3] RX_OVF
//   1 STATUS W — сброс RX_OVF
// Приёмник uart_rx стоит в soc_top (общий с загрузчиком): сюда приходят rx_data / rx_valid.
module uart_periph #(
    parameter CLK_HZ     = 27_000_000,
    parameter BAUD       = 115200,
    parameter FIFO_DEPTH = 32
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire [7:0]  addr,
    input  wire        we,
    input  wire        re,
    input  wire [15:0] wdata,
    output reg  [15:0] rdata,
    input  wire [7:0]  rx_data,
    input  wire        rx_valid,
    output wire        tx
);
    localparam [7:0] R_DATA   = 8'h00,
                     R_STATUS = 8'h01;

    wire wr_data_reg   = sel && we && (addr == R_DATA);
    wire wr_status_reg = sel && we && (addr == R_STATUS);
    wire rd_data_reg   = sel && re && (addr == R_DATA);

    // ---- передача: FIFO → uart_tx ----
    wire [7:0] txf_dout;
    wire       txf_empty, txf_full;
    wire       tx_busy;
    wire       tx_start = !txf_empty && !tx_busy;   // передатчик свободен — берём байт

    sync_fifo #(.WIDTH(8), .DEPTH(FIFO_DEPTH)) u_txf (
        .clk     (clk),
        .rst     (rst),
        .wr_en   (wr_data_reg),
        .wr_data (wdata[7:0]),
        .rd_en   (tx_start),
        .rd_data (txf_dout),
        .empty   (txf_empty),
        .full    (txf_full)
    );

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk   (clk),
        .rst   (rst),
        .data  (txf_dout),
        .start (tx_start),
        .busy  (tx_busy),
        .tx    (tx)
    );

    // ---- приём: поток байтов → FIFO ----
    wire [7:0] rxf_dout;
    wire       rxf_empty, rxf_full;
    reg        rx_ovf;

    sync_fifo #(.WIDTH(8), .DEPTH(FIFO_DEPTH)) u_rxf (
        .clk     (clk),
        .rst     (rst),
        .wr_en   (rx_valid),
        .wr_data (rx_data),
        .rd_en   (rd_data_reg),
        .rd_data (rxf_dout),
        .empty   (rxf_empty),
        .full    (rxf_full)
    );

    // флаг переполнения: байт пришёл, а FIFO полно (установка важнее сброса)
    always @(posedge clk) begin
        if (rst)
            rx_ovf <= 1'b0;
        else if (rx_valid && rxf_full)
            rx_ovf <= 1'b1;
        else if (wr_status_reg)
            rx_ovf <= 1'b0;
    end

    wire tx_idle = txf_empty && !tx_busy;

    always @(posedge clk) begin
        if (rst)
            rdata <= 16'h0000;
        else if (sel && re) begin
            case (addr)
            R_DATA:   rdata <= rxf_empty ? 16'h0000 : {8'h00, rxf_dout};
            R_STATUS: rdata <= {12'h000, rx_ovf, tx_idle, txf_full, !rxf_empty};
            default:  rdata <= 16'h0000;
            endcase
        end
    end

    // старший байт wdata не используется
    wire unused_ok = &{1'b0, wdata[15:8]};
endmodule

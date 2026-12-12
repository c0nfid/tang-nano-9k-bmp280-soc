// Беззнаковый последовательный делитель 32/32 (восстанавливающий алгоритм).
// Один бит частного за такт: от start до done — 33 такта.
// start принимается только при busy = 0. quotient/remainder используются как
// рабочие регистры: результат действителен с такта done и хранится до следующего start.
// Деление на 0: quotient = 32'hFFFFFFFF, remainder = dividend.
module divu32 (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [31:0] dividend,
    input  wire [31:0] divisor,
    output reg         busy,
    output reg         done,       // строб 1 такт
    output reg  [31:0] quotient,
    output reg  [31:0] remainder
);
    reg [31:0] dvsr;   // делитель
    reg [4:0]  cnt;    // номер шага 0..31

    // Сдвиг остатка с вдвиганием очередного бита делимого и пробное вычитание.
    // Если shifted[32] = 1, то shifted > dvsr заведомо, а младшие 32 бита разности верны.
    wire [32:0] shifted = {remainder, quotient[31]};
    wire [32:0] diff    = {1'b0, shifted[31:0]} - {1'b0, dvsr};
    wire        fits    = shifted[32] | ~diff[32];   // shifted >= dvsr

    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            busy      <= 1'b0;
            cnt       <= 5'd0;
            dvsr      <= 32'd0;
            quotient  <= 32'd0;
            remainder <= 32'd0;
        end else if (!busy) begin
            if (start) begin
                busy      <= 1'b1;
                cnt       <= 5'd0;
                dvsr      <= divisor;
                quotient  <= dividend;  // делимое выдвигается старшими битами вперёд
                remainder <= 32'd0;
            end
        end else begin
            // при fits разность < dvsr, иначе shifted < dvsr — в обоих случаях влезает в 32 бита
            remainder <= fits ? diff[31:0] : shifted[31:0];
            quotient  <= {quotient[30:0], fits};
            cnt       <= cnt + 5'd1;
            if (cnt == 5'd31) begin
                busy <= 1'b0;
                done <= 1'b1;
            end
        end
    end
endmodule

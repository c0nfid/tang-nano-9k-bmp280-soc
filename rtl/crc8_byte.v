// Один шаг CRC-8/SMBUS (полином 0x07, старший бит первым, без отражения):
// crc_out = CRC после обработки байта data при текущем значении crc_in.
// Чисто комбинационная схема.
module crc8_byte (
    input  wire [7:0] crc_in,
    input  wire [7:0] data,
    output wire [7:0] crc_out
);
    reg [7:0] c;
    integer   i;

    always @* begin
        c = crc_in ^ data;
        for (i = 0; i < 8; i = i + 1)
            c = {c[6:0], 1'b0} ^ (8'h07 & {8{c[7]}});   // сдвиг и XOR с полиномом
    end

    assign crc_out = c;
endmodule

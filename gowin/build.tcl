# Сборка без IDE:  gw_sh gowin/build.tcl   (результат: gowin/impl/pnr/plis_soc.fs)
# Пути отсчитываются от папки этого скрипта.
cd [file dirname [file normalize [info script]]]
set_device -name GW1NR-9C GW1NR-LV9QN88PC6/I5
add_file -type verilog ../rtl/bmp280_comp.v
add_file -type verilog ../rtl/bmp280_comp_periph.v
add_file -type verilog ../rtl/cpu_risc16.v
add_file -type verilog ../rtl/crc8_byte.v
add_file -type verilog ../rtl/crc8_periph.v
add_file -type verilog ../rtl/divu32.v
add_file -type verilog ../rtl/dram.v
add_file -type verilog ../rtl/font_rom.v
add_file -type verilog ../rtl/i2c_master.v
add_file -type verilog ../rtl/i2c_periph.v
add_file -type verilog ../rtl/imem.v
add_file -type verilog ../rtl/lcd_periph.v
add_file -type verilog ../rtl/load_periph.v
add_file -type verilog ../rtl/soc_top.v
add_file -type verilog ../rtl/st7789_text.v
add_file -type verilog ../rtl/sync_fifo.v
add_file -type verilog ../rtl/sys_periph.v
add_file -type verilog ../rtl/uart_loader.v
add_file -type verilog ../rtl/uart_periph.v
add_file -type verilog ../rtl/uart_rx.v
add_file -type verilog ../rtl/uart_tx.v
add_file -type cst tang_nano_9k.cst
add_file -type sdc timing.sdc
set_option -top_module soc_top
set_option -verilog_std sysv2017
set_option -output_base_name plis_soc
set_option -use_sspi_as_gpio 1
set_option -use_mspi_as_gpio 1
set_option -use_jtag_as_gpio 0
set_option -timing_driven 1
run all

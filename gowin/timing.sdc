// Тактовая частота 27 МГц (генератор платы, вывод 52) — по ней Gowin считает Fmax.
// Асинхронные входы проходят через синхронизаторы, выходы медленные — их пути не анализируются.
create_clock -name sys_clk -period 37.037 [get_ports {clk}]
set_false_path -from [get_ports {btn_user_n uart_rx i2c_sda i2c_scl}]
set_false_path -to [get_ports {uart_tx i2c_sda i2c_scl led[*] lcd_resetn lcd_clk lcd_cs lcd_rs lcd_data load_out load_pwm}]

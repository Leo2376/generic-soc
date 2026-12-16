
This Soc is written in verilog and is composed of : 

- cva6 , it is a cpu configured to run linuxin 64b with 16+16kbyte cache.
  you can clone the github repo inside ./deps. and make it a submodule
  with 50Mhz clock.  
  
- serial_link a serial link for off chip connection , itisanIP from ETHZ pulp found in github
  you can clone the github repo inside ./deps. and make it a submodule
  The serial link  subsystem is composed of
  system bus axi 32b -> serial link #1 with 4x channels of 8 lanes ---> serial link#2 receiving only the 72x wires -->axi width conversion 32b to 128b -> DDR2 interface

- you  can clone in deps : git@github.com:Leo2376/serial-test.git  
  and you can use it as reference or startpoint,  it has the two serial link with ddr subsytem and axi width converter.
  but cpu is different thought.
  dont make it a submodule , it wontbepart of the project ,so if you need sourceandscript from there , re copy them intoour project. 

- a 32b axi system bus.

- a uart IP for console boot

- a qspi interface for external 4bit flash . 

- a bank of 8x gpio 

- a timer

- a software environment for generate alunx image with build root . the minimal linux boot kernal+initramfs should be ideally < 8Mbyte  
- a ethernet interface with linux driver support

- an on chip memory attached to system bus

- the target fpga is nexys4ddr with 128mbyte ddr2 ram.

=> the system is expected to bootlinux onconsole with bash terminal on uart.

- vivado is available in /home/leo/prj/2025.2/Vivado/bin/vivado

- iverilog is available 

- the nexys4ddr board is connected so youcan test fpga prog once the project is generated and verified . 

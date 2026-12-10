/*
 * tt_um_hahazhar_mypet — a Tamagotchi-style virtual pet for one Tiny Tapeout tile.
 * VGA version: runs on https://vga-playground.com/ and on a TinyVGA Pmod.
 *
 * Clock : 25.175 MHz (VGA pixel clock), 640x480 @ 60 Hz.
 * The pet lives on an 8x8 "LED matrix" drawn in the middle of the screen.
 *
 * Self-contained: project.v is the only source file (works in any VGA Playground preset).
 *
 * Controls (Gamepad Pmod, or the playground's gamepad buttons / keyboard):
 *   A or Start  open menu / confirm / new egg after death
 *   B           back / status screen
 *   Left/Right  move through the menu / guess in the game
 *   Select      mute or unmute the buzzer
 * Plain push buttons also work: ui_in[0] = left, ui_in[1] = OK (guess right), ui_in[2] = back.
 *   ui_in[3] = STEP: tilt switch. Every change counts as a step (in the playground: press 3).
 *   ui_in[7] = FAST: game time runs ~500x faster, and each step counts as 625 steps.
 * Outputs: uo_out = TinyVGA Pmod. uio_out[7] = buzzer (Tiny Tapeout Audio Pmod),
 *          uio_out[0] = "needs attention" LED.
 *
 * Life cycle: egg (hatches after 5 min) -> baby -> adult after 24 h.
 * Which of 3 adult forms it grows into depends on how often it was neglected.
 * Hunger and happiness drop every hour; poop and sickness appear at random.
 * Starved or sick for 8 h -> it dies. Press A on the grave for a new egg.
 *
 * Walking counts as playing: every 625 steps adds 1 happiness, and the status
 * screen's top row fills one dot per 625 steps (full row = 5,000 steps).
 * Each 24 h (counted from reset), hitting 5,000 steps cancels one neglect
 * mark; missing it adds one.
 */
`default_nettype none

module tt_um_hahazhar_mypet #(
    // FAST mode: one game second every 2^FAST_LINES lines (at the pixels where
    // hpos is a multiple of 2^FAST_PIX). Defaults: 8 game seconds per frame.
    // The simulation tests use FAST_LINES = 0, FAST_PIX = 6 to get through days quickly.
    parameter FAST_LINES = 6,
    parameter FAST_PIX   = 10
) (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
  localparam EGG = 2'd0, BABY = 2'd1, ADULT = 2'd2, DEAD = 2'd3;
  localparam M_PET = 3'd0, M_MENU = 3'd1, M_GAME = 3'd2, M_STAT = 3'd3, M_REACT = 3'd4;
  localparam I_FEED = 2'd0, I_PLAY = 2'd1, I_CLEAN = 2'd2;
  localparam S_EGG = 4'd0, S_BABY = 4'd1, S_AD0 = 4'd2, S_DEAD = 4'd5, S_FOOD = 4'd6,
             S_QUES = 4'd10, S_HEART = 4'd11, S_CROSS = 4'd12;
  localparam [5:0] DECAY_MIN = 6'd60;   // minutes between hunger/happiness drops
  localparam [9:0] STEP_UNIT = 10'd625; // steps per happiness point (8 units = 5,000)

  wire fast = ui_in[7];

  // ---------------------------------------------------------------- reset
  // Every register is reset asynchronously (the reset pin forces the flip-flop directly),
  // so gate-level simulation never keeps unknown values. The reset is released in step
  // with the clock, two clocks after rst_n goes high.
  reg [1:0] rst_sync;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) rst_sync <= 2'b00;
    else rst_sync <= {rst_sync[0], 1'b1};
  wire rst_ok = rst_sync[1];

  // ---------------------------------------------------------------- VGA timing
  wire hsync, vsync, display_on;
  wire [9:0] hpos, vpos;
  pet_vga_timing vga_timing (
      .clk(clk), .rst_n(rst_ok), .hsync(hsync), .vsync(vsync),
      .display_on(display_on), .hpos(hpos), .vpos(vpos)
  );

  // ---------------------------------------------------------------- timebase
  // Everything counts frames (60 per second). Ticks sit on different pixels
  // so no two of them ever update the same register in the same clock.
  reg  [5:0] fc;  // frame counter 0..59
  wire frame_tick = (hpos == 10'd0) && (vpos == 10'd0);
  wire real_sec   = frame_tick && (fc == 6'd59);
  localparam [10:0] LINE_MASK = (11'd1 << FAST_LINES) - 11'd1;
  localparam [10:0] PIX_MASK  = (11'd1 << FAST_PIX) - 11'd1;
  wire fast_tick  = (({1'b0, hpos} & PIX_MASK) == 11'd0) && (({1'b0, vpos} & LINE_MASK) == 11'd0);
  wire sec_tick   = fast ? fast_tick : real_sec;            // 1 game second
  wire smp_tick   = (hpos == 10'd2) && (vpos == 10'd0);      // 60 Hz button sampling
  wire stp_tick   = (hpos == 10'd4) && (vpos == 10'd0);      // 60 Hz step sampling
  always @(posedge clk or negedge rst_ok)
    if (!rst_ok) fc <= 6'd0;
    else if (frame_tick) fc <= (fc == 6'd59) ? 6'd0 : fc + 1'b1;
  wire half = (fc >= 6'd30);  // toggles twice a second

  // ---------------------------------------------------------------- inputs
  wire gp_b, gp_y, gp_select, gp_start, gp_up, gp_down, gp_left, gp_right;
  wire gp_a, gp_x, gp_l, gp_r, gp_present;
  pet_gamepad gamepad (
      .rst_n(rst_ok), .clk(clk),
      .pmod_data(ui_in[6]), .pmod_clk(ui_in[5]), .pmod_latch(ui_in[4]),
      .buttons({gp_b, gp_y, gp_select, gp_start, gp_up, gp_down,
                gp_left, gp_right, gp_a, gp_x, gp_l, gp_r}),
      .is_present(gp_present)
  );

  reg  [3:0] pin_s1, pin_s2;  // ui_in[3:0], synchronised
  reg  [7:0] prev;
  always @(posedge clk or negedge rst_ok) begin
    if (!rst_ok) begin
      pin_s1 <= 4'd0; pin_s2 <= 4'd0;
    end else begin
      pin_s1 <= ui_in[3:0];
      pin_s2 <= pin_s1;
    end
  end
  // Button levels, sampled once a frame; a press is a 0 -> 1 change between frames.
  // [0] pin left  [1] pin OK  [2] pin back  [3] pad left  [4] pad right
  // [5] pad B (back)  [6] pad A or Start (OK)  [7] pad Select (mute)
  wire [7:0] lvl = {gp_select, gp_a | gp_start, gp_b, gp_right, gp_left, pin_s2[2:0]};
  always @(posedge clk or negedge rst_ok)
    if (!rst_ok) prev <= 8'd0;
    else if (smp_tick) prev <= lvl;
  wire [7:0] hit = smp_tick ? (lvl & ~prev) : 8'd0;
  wire pin_ok   = hit[1];
  wire ev_left  = hit[0] | hit[3];
  wire ev_right = hit[4];
  wire ev_back  = hit[2] | hit[5];
  wire ev_ok    = hit[1] | hit[6];
  wire ev_mute  = hit[7];
  wire ev_any   = ev_ok | ev_back | ev_left | ev_right;

  // ---------------------------------------------------------------- step detector
  // A tilt switch rattles several times per footfall: count the first change,
  // then ignore the switch for ~270 ms (16 frames). Allows up to ~4 steps/s.
  reg       t_prev;
  reg [3:0] lock;
  always @(posedge clk or negedge rst_ok) begin
    if (!rst_ok) begin
      t_prev <= 1'b0; lock <= 4'd0;
    end else if (stp_tick) begin
      t_prev <= pin_s2[3];
      if (lock != 4'd0) lock <= lock - 1'b1;
      else if (pin_s2[3] != t_prev) lock <= fast ? 4'd1 : 4'd15;
    end
  end
  wire footstep = stp_tick && (lock == 4'd0) && (pin_s2[3] != t_prev);

  // ---------------------------------------------------------------- randomness
  reg [15:0] lfsr;
  always @(posedge clk or negedge rst_ok)
    if (!rst_ok) lfsr <= 16'hACE1;
    else lfsr <= {1'b0, lfsr[15:1]} ^ (lfsr[0] ? 16'hB400 : 16'h0000);

  // ---------------------------------------------------------------- game state
  reg [1:0] stage, form, poop, item, react_t;
  reg [3:0] hunger, happy, care_miss, units;
  reg [2:0] neglect, mode;
  reg       sick, target, react_ok, mute, look;
  reg [5:0] sec, minute, dq;
  reg [4:0] age_h, hod;
  reg [9:0] walk;

  wire min_tick   = sec_tick && (sec == 6'd59);
  wire hour_tick  = min_tick && (minute == 6'd59);
  wire decay_tick = min_tick && (dq == DECAY_MIN - 6'd1);
  wire day_tick   = sec_tick && (hod == 5'd23) && (minute == 6'd59) && (sec == 6'd30);
  wire alive      = (stage == BABY) || (stage == ADULT);

  always @(posedge clk or negedge rst_ok) begin
    if (!rst_ok) begin
      stage <= EGG; form <= 2'd0; hunger <= 4'd15; happy <= 4'd15; poop <= 2'd0;
      sick <= 1'b0; care_miss <= 4'd0; neglect <= 3'd0; sec <= 6'd0; minute <= 6'd0;
      dq <= 6'd0; age_h <= 5'd0; mode <= M_PET; item <= I_FEED; react_t <= 2'd0;
      react_ok <= 1'b0; target <= 1'b0; walk <= 10'd0; units <= 4'd0; hod <= 5'd0;
      mute <= 1'b0; look <= 1'b0;
    end else begin
      // clock
      if (sec_tick) sec <= (sec == 6'd59) ? 6'd0 : sec + 1'b1;
      if (min_tick) begin
        minute <= (minute == 6'd59) ? 6'd0 : minute + 1'b1;
        dq     <= (dq == DECAY_MIN - 6'd1) ? 6'd0 : dq + 1'b1;
      end
      if (hour_tick) hod <= (hod == 5'd23) ? 5'd0 : hod + 1'b1;
      if (hour_tick && alive && age_h != 5'd31) age_h <= age_h + 1'b1;
      if (real_sec) look <= lfsr[3];  // turn round at random

      // life cycle
      if (min_tick && stage == EGG && minute == 6'd4) stage <= BABY;
      if (hour_tick && stage == BABY && age_h == 5'd23) begin
        stage <= ADULT;
        form  <= (care_miss < 4'd2) ? 2'd0 : (care_miss < 4'd6) ? 2'd1 : 2'd2;
      end
      if (decay_tick && alive) begin
        if (hunger != 4'd0) hunger <= hunger - 1'b1;
        if (happy  != 4'd0) happy  <= happy - 1'b1;
        if (lfsr[1:0] == 2'b00 && poop != 2'd3) poop <= poop + 1'b1;
        if ((poop == 2'd3 || hunger == 4'd0) && lfsr[2]) sick <= 1'b1;
        if ((hunger == 4'd0 || happy == 4'd0) && care_miss != 4'hf) care_miss <= care_miss + 1'b1;
        if (hunger == 4'd0 || sick) begin
          if (neglect == 3'd7) stage <= DEAD; else neglect <= neglect + 1'b1;
        end else neglect <= 3'd0;
      end

      // steps: walking counts as playing
      if (footstep) begin
        if (fast || walk == STEP_UNIT - 10'd1) begin
          walk <= 10'd0;
          if (units != 4'd8) units <= units + 1'b1;
          if (alive) begin
            if (happy != 4'd15) happy <= happy + 1'b1;
            if (units == 4'd7 && mode == M_PET) begin  // just hit 5,000: celebrate
              mode <= M_REACT; react_t <= 2'd0; react_ok <= 1'b1;
            end
          end
        end else walk <= walk + 1'b1;
      end

      // end of each 24 h: did you walk 5,000 steps?
      if (day_tick) begin
        if (alive) begin
          if (units == 4'd8) begin
            if (care_miss != 4'd0) care_miss <= care_miss - 1'b1;
          end else if (care_miss != 4'hf) care_miss <= care_miss + 1'b1;
        end
        units <= 4'd0; walk <= 10'd0;
      end

      // reaction screen times out after ~2 s
      if (mode == M_REACT && real_sec) begin
        if (react_t == 2'd2) mode <= M_PET; else react_t <= react_t + 1'b1;
      end

      // buttons
      if (ev_mute) mute <= ~mute;
      if (ev_any) begin
        case (mode)
          M_PET: begin
            if (stage == DEAD) begin
              if (ev_ok) begin  // new egg
                stage <= EGG; form <= 2'd0; hunger <= 4'd15; happy <= 4'd15; poop <= 2'd0;
                sick <= 1'b0; care_miss <= 4'd0; neglect <= 3'd0; sec <= 6'd0;
                minute <= 6'd0; dq <= 6'd0; age_h <= 5'd0;
              end
            end else if (ev_back) mode <= M_STAT;
            else if (stage != EGG) begin
              mode <= M_MENU; item <= I_FEED;
            end
          end
          M_MENU: begin
            if (ev_back) mode <= M_PET;
            else if (ev_ok) begin
              mode <= M_REACT; react_t <= 2'd0; react_ok <= 1'b1;
              case (item)
                I_FEED:  hunger <= (hunger > 4'd11) ? 4'd15 : hunger + 4'd4;
                I_PLAY:  begin mode <= M_GAME; target <= lfsr[0]; end
                I_CLEAN: begin react_ok <= (poop != 2'd0); poop <= 2'd0; end
                default: begin react_ok <= sick; sick <= 1'b0; end  // medicine
              endcase
            end
            else if (ev_right) item <= item + 1'b1;
            else item <= item - 1'b1;  // left
          end
          M_GAME: begin  // guess which way the pet will look
            if (ev_back) mode <= M_PET;
            else if (ev_left || ev_right || pin_ok) begin
              react_ok <= ((ev_right || pin_ok) == target);
              if ((ev_right || pin_ok) == target) happy <= (happy > 4'd11) ? 4'd15 : happy + 4'd4;
              mode <= M_REACT; react_t <= 2'd0;
            end
          end
          default: mode <= M_PET;  // status or reaction screen: any button goes back
        endcase
      end

      if (stage == DEAD && mode != M_PET && !ev_any) mode <= M_PET;
    end
  end

  // ---------------------------------------------------------------- sprites
  // 8x8, row 0 = top = most significant byte, bit 7 = leftmost dot.
  function [7:0] sprite(input [3:0] id, input [2:0] row);
    reg [63:0] s;
    begin
      case (id)
        4'd0:    s = 64'h00183C6E7E763C00;  // egg
        4'd1:    s = 64'h00003C5A7E663C00;  // baby
        4'd2:    s = 64'h00427EDBFFBD7E24;  // adult, well cared for
        4'd3:    s = 64'h003C42A581BD423C;  // adult, average
        4'd4:    s = 64'h00007EDBFFE77E42;  // adult, neglected
        4'd5:    s = 64'h003C7EDBFF7E5A00;  // skull
        4'd6:    s = 64'h00040876FFFF7E3C;  // menu: food
        4'd7:    s = 64'h003C7EEFF77E3C00;  // menu: play
        4'd8:    s = 64'h010204083078FCAA;  // menu: clean
        4'd9:    s = 64'h000C1E3A74783000;  // menu: medicine
        4'd10:   s = 64'h003C66060C180018;  // game: ?
        4'd11:   s = 64'h0066FFFFFF7E3C18;  // heart
        4'd12:   s = 64'hC3663C18183C66C3;  // cross
        default: s = 64'h0;
      endcase
      sprite = s[8*(7-row) +: 8];
    end
  endfunction

  function [7:0] bar(input [3:0] x);  // 0..15 -> 0..8 dots from the left
    bar = ~(8'hFF >> (({1'b0, x} + 5'd1) >> 1));  // 5 bits so 15+1 does not wrap
  endfunction

  function [7:0] rev(input [7:0] x);
    rev = {x[0], x[1], x[2], x[3], x[4], x[5], x[6], x[7]};
  endfunction

  // ---------------------------------------------------------------- picture
  // The 8x8 matrix: 32x32-pixel cells, 256x256 pixels, centred on screen.
  localparam [9:0] X0 = 10'd192, Y0 = 10'd112;
  wire [7:0] mx = hpos[7:0] - X0[7:0];  // position inside the matrix (low 8 bits are enough)
  wire [7:0] my = vpos[7:0] - Y0[7:0];
  wire in_m   = (hpos >= X0) && (hpos < X0 + 10'd256) && (vpos >= Y0) && (vpos < Y0 + 10'd256);
  wire in_box = (hpos >= X0 - 10'd8) && (hpos < X0 + 10'd264) &&
                (vpos >= Y0 - 10'd8) && (vpos < Y0 + 10'd264);
  wire [2:0] r = my[7:5];
  wire [2:0] c = mx[7:5];
  wire [3:0] ex = mx[4] ? ~mx[3:0] : mx[3:0];  // 0 at a cell's edge, 15 at its middle
  wire [3:0] ey = my[4] ? ~my[3:0] : my[3:0];
  wire dot = (ex >= 4'd2) && (ey >= 4'd2) && (({1'b0, ex} + {1'b0, ey}) >= 5'd10);

  reg [3:0] sid;
  always @* begin
    case (mode)
      M_MENU:  sid = S_FOOD + {2'b00, item};
      M_GAME:  sid = S_QUES;
      M_REACT: sid = react_ok ? S_HEART : S_CROSS;
      default: case (stage)
                 EGG:     sid = S_EGG;
                 BABY:    sid = S_BABY;
                 ADULT:   sid = S_AD0 + {2'b00, form};
                 default: sid = S_DEAD;
               endcase
    endcase
  end

  wire       pet_view = (mode == M_PET);
  wire       bob      = pet_view && (stage != DEAD) && half;   // hop twice a second
  wire       flip     = pet_view && (stage != DEAD) && look;
  wire [2:0] srow     = (bob && r != 3'd7) ? r + 3'd1 : r;
  wire [7:0] raw      = (bob && r == 3'd7) ? 8'h00 : sprite(sid, srow);
  wire       poop_dot = pet_view && (r == 3'd7) && (c >= 3'd5) && ({1'b0, c} >= 4'd8 - {2'b0, poop});
  wire       sick_dot = pet_view && (r == 3'd0) && (c == 3'd0) && sick && half;
  wire [7:0] step_bar = ~(8'hFF >> units);  // one dot per 625 steps today
  reg  [7:0] stat_row;
  always @* begin
    case (r)
      3'd0:       stat_row = step_bar;
      3'd1, 3'd2: stat_row = bar(hunger);
      3'd5, 3'd6: stat_row = bar(happy);
      3'd7:       stat_row = {sick, 4'b0, poop == 2'd3, poop >= 2'd2, poop != 2'd0};
      default:    stat_row = 8'h00;
    endcase
  end
  wire [7:0] row_bits = (mode == M_STAT) ? stat_row : (flip ? rev(raw) : raw);
  wire       lit      = row_bits[3'd7 - c] | poop_dot | sick_dot;

  // colours as {RR, GG, BB}
  reg [5:0] fg;
  always @* begin
    case (mode)
      M_MENU:  fg = 6'b11_11_00;                              // yellow icons
      M_GAME:  fg = 6'b00_11_11;                              // cyan "?"
      M_REACT: fg = react_ok ? 6'b11_01_10 : 6'b11_00_00;     // pink heart / red cross
      M_STAT:  case (r)
                 3'd0:       fg = 6'b00_11_11;                // steps: cyan
                 3'd1, 3'd2: fg = 6'b11_10_00;                // hunger: orange
                 3'd5, 3'd6: fg = 6'b11_01_11;                // happiness: pink
                 default:    fg = (c == 3'd0) ? 6'b11_00_00 : 6'b10_01_00;  // sick / poop
               endcase
      default: if (sick_dot)      fg = 6'b11_00_00;
               else if (poop_dot) fg = 6'b10_01_00;
               else case (stage)
                 EGG:   fg = 6'b11_11_11;
                 BABY:  fg = 6'b11_11_01;
                 ADULT: fg = (form == 2'd0) ? 6'b01_11_01 : (form == 2'd1) ? 6'b11_10_01 : 6'b10_01_11;
                 default: fg = 6'b10_10_10;
               endcase
    endcase
  end

  wire attention = alive && (hunger == 4'd0 || happy == 4'd0 || poop == 2'd3 || sick);
  wire [5:0] pix = !display_on            ? 6'b00_00_00 :
                   in_m                   ? (dot ? (lit ? fg : 6'b00_00_01) : 6'b00_00_00) :
                   (in_box && attention && half) ? 6'b11_00_00 :  // flashing red frame
                   6'b00_00_00;
  reg [5:0] rgb;
  always @(posedge clk or negedge rst_ok) if (!rst_ok) rgb <= 6'd0; else rgb <= pix;

  // TinyVGA Pmod: {hsync, B0, G0, R0, vsync, B1, G1, R1}
  assign uo_out = {hsync, rgb[0], rgb[2], rgb[4], vsync, rgb[1], rgb[3], rgb[5]};

  // ---------------------------------------------------------------- buzzer
  // ~2 kHz chirp for the first 0.13 s of every game minute while the pet needs you.
  wire beep = attention && !mute && (sec == 6'd0) && (fc < 6'd8) && vpos[3];
  assign uio_out = {beep, 6'b0, attention};
  assign uio_oe  = 8'b1000_0001;

  wire _unused = &{ena, uio_in, gp_y, gp_up, gp_down, gp_x, gp_l, gp_r, gp_present, 1'b0};
endmodule

/*
 * pet_vga_timing — 640x480 @ 60 Hz sync generator, same timing as the playground's
 * hvsync_generator.v, but with an explicit reset on every register so the
 * gate-level simulation starts from known values.
 */
module pet_vga_timing (
    input  wire       clk,
    input  wire       rst_n,
    output reg        hsync,
    output reg        vsync,
    output wire       display_on,
    output reg  [9:0] hpos,
    output reg  [9:0] vpos
);
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hpos <= 10'd0; vpos <= 10'd0; hsync <= 1'b1; vsync <= 1'b1;
    end else begin
      hsync <= ~(hpos >= 10'd656 && hpos <= 10'd751);  // active low
      vsync <= ~(vpos >= 10'd490 && vpos <= 10'd491);  // active low
      if (hpos == 10'd799) begin
        hpos <= 10'd0;
        vpos <= (vpos == 10'd524) ? 10'd0 : vpos + 1'b1;
      end else hpos <= hpos + 1'b1;
    end
  end
  assign display_on = (hpos < 10'd640) && (vpos < 10'd480);
endmodule

/*
 * pet_gamepad — reads the Tiny Tapeout Gamepad Pmod (and the VGA Playground's
 * emulation of it). Same protocol as gamepad_pmod_single in gamepad_pmod.v,
 * included here so project.v works in any playground preset.
 * buttons = {b, y, select, start, up, down, left, right, a, x, l, r}, 1 = pressed.
 */
module pet_gamepad (
    input  wire        rst_n,
    input  wire        clk,
    input  wire        pmod_data,
    input  wire        pmod_clk,
    input  wire        pmod_latch,
    output wire [11:0] buttons,
    output wire        is_present
);
  reg [1:0]  data_s, clk_s, latch_s;
  reg        clk_prev, latch_prev;
  reg [11:0] shift_reg, data_reg;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      data_s <= 2'b0; clk_s <= 2'b0; latch_s <= 2'b0;
      clk_prev <= 1'b0; latch_prev <= 1'b0;
      shift_reg <= 12'hfff; data_reg <= 12'hfff;  // all ones = no controller
    end else begin
      data_s  <= {data_s[0], pmod_data};
      clk_s   <= {clk_s[0], pmod_clk};
      latch_s <= {latch_s[0], pmod_latch};
      clk_prev   <= clk_s[1];
      latch_prev <= latch_s[1];
      if (latch_s[1] && !latch_prev) data_reg <= shift_reg;
      if (clk_s[1] && !clk_prev) shift_reg <= {shift_reg[10:0], data_s[1]};
    end
  end
  assign is_present = (data_reg != 12'hfff);
  assign buttons    = is_present ? data_reg : 12'h000;
endmodule

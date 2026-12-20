// Activity-log entry. Kept in a header so the Arduino IDE's generated
// function prototypes (placed above the sketch code) can see the type.
#pragma once
#include <stdint.h>

struct Event {
  uint32_t ms;
  char kind[8];     // join, leave, cmd, link
  char user[17];
  char text[40];
};

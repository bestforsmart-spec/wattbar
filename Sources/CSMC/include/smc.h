#pragma once
#include <stdbool.h>

/// Opens a connection to AppleSMC. Reading needs no root.
bool smc_open(void);
void smc_close(void);

/// Reads a numeric SMC key (flt, sp78, fpe2, ui8/16/32, si8/16) into *out.
/// Returns false when the key does not exist on this Mac.
bool smc_read_number(const char *key, double *out);

/*
 *  SPDX-License-Identifier: MIT
 */

#include "api.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now_seconds(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
}

static void fill_message(unsigned char* message, size_t message_len) {
  for (size_t i = 0; i < message_len; ++i) {
    message[i] = (unsigned char)((i * 131u + 17u) & 0xffu);
  }
}

int main(int argc, char** argv) {
  const unsigned long repetitions = argc > 1 ? strtoul(argv[1], NULL, 10) : 100;
  const size_t message_len        = argc > 2 ? strtoull(argv[2], NULL, 10) : 32;

  if (repetitions == 0) {
    fprintf(stderr, "usage: %s [repetitions] [message_len]\n", argv[0]);
    return 2;
  }

  unsigned char pk[CRYPTO_PUBLICKEYBYTES] = {0};
  unsigned char sk[CRYPTO_SECRETKEYBYTES] = {0};
  unsigned char* message                  = malloc(message_len);
  unsigned char* signed_message           = malloc(message_len + CRYPTO_BYTES);
  unsigned char* opened_message           = malloc(message_len);

  if (!message || !signed_message || !opened_message) {
    fprintf(stderr, "allocation failed\n");
    free(message);
    free(signed_message);
    free(opened_message);
    return 2;
  }

  fill_message(message, message_len);

  const double keygen_start = now_seconds();
  for (unsigned long i = 0; i < repetitions; ++i) {
    if (crypto_sign_keypair(pk, sk) != 0) {
      fprintf(stderr, "crypto_sign_keypair failed at iteration %lu\n", i);
      free(message);
      free(signed_message);
      free(opened_message);
      return 1;
    }
  }
  const double keygen_elapsed = now_seconds() - keygen_start;

  unsigned long long signed_message_len = message_len + CRYPTO_BYTES;
  uint64_t checksum                     = 0;

  const double sign_start = now_seconds();
  for (unsigned long i = 0; i < repetitions; ++i) {
    signed_message_len = message_len + CRYPTO_BYTES;
    if (crypto_sign(signed_message, &signed_message_len, message, message_len, sk) != 0) {
      fprintf(stderr, "crypto_sign failed at iteration %lu\n", i);
      free(message);
      free(signed_message);
      free(opened_message);
      return 1;
    }
    checksum ^= signed_message[(i + signed_message_len - 1) % signed_message_len];
  }
  const double sign_elapsed = now_seconds() - sign_start;

  const double verify_start = now_seconds();
  for (unsigned long i = 0; i < repetitions; ++i) {
    unsigned long long opened_message_len = message_len;
    if (crypto_sign_open(opened_message, &opened_message_len, signed_message, signed_message_len,
                         pk) != 0) {
      fprintf(stderr, "crypto_sign_open failed at iteration %lu\n", i);
      free(message);
      free(signed_message);
      free(opened_message);
      return 1;
    }
    if (opened_message_len != message_len || memcmp(opened_message, message, message_len) != 0) {
      fprintf(stderr, "crypto_sign_open returned an unexpected message at iteration %lu\n", i);
      free(message);
      free(signed_message);
      free(opened_message);
      return 1;
    }
    checksum ^= opened_message[i % message_len];
  }
  const double verify_elapsed = now_seconds() - verify_start;

  printf("%zu,%zu,%zu,", (size_t)CRYPTO_PUBLICKEYBYTES, (size_t)CRYPTO_SECRETKEYBYTES,
         (size_t)(signed_message_len - (unsigned long long)message_len));
  printf("%.9f,%.9f,%.6f,", keygen_elapsed, keygen_elapsed * 1000.0 / (double)repetitions,
         (double)repetitions / keygen_elapsed);
  printf("%.9f,%.9f,%.6f,", sign_elapsed, sign_elapsed * 1000.0 / (double)repetitions,
         (double)repetitions / sign_elapsed);
  printf("%.9f,%.9f,%.6f,", verify_elapsed, verify_elapsed * 1000.0 / (double)repetitions,
         (double)repetitions / verify_elapsed);
  printf("%llu\n", (unsigned long long)checksum);

  free(message);
  free(signed_message);
  free(opened_message);
  return 0;
}

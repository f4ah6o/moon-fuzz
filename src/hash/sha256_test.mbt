///|
test "SHA-256 NIST FIPS 180-4 test vectors" {
  assert_eq(
    @hash.sha256_hex(b""),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    @hash.sha256_hex(b"abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    @hash.sha256_hex(
      b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
    ),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
  assert_eq(@hash.sha256(b"abc").length(), 32)
}

///|
test "SHA-256 handles binary NUL and 0xff bytes" {
  let digest = @hash.sha256_hex(b"\x00\xff\x80\x2a")
  assert_eq(digest.length(), 64)
  assert_not_eq(digest, @hash.sha256_hex(b"\x00\xff\x80\x2b"))
}

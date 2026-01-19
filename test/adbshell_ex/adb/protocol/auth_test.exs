defmodule AdbShellEx.ADB.Protocol.AuthTest do
  use ExUnit.Case, async: true

  alias AdbShellEx.ADB.Protocol.Auth

  setup_all do
    # Generate a 2048-bit RSA key for testing
    private_key = :public_key.generate_key({:rsa, 2048, 65537})
    
    # Encode as PEM for testing load_private_key
    pem_entry = :public_key.pem_entry_encode(:RSAPrivateKey, private_key)
    pem = :public_key.pem_encode([pem_entry])
    
    {:ok, private_key: private_key, pem: pem}
  end

  describe "load_private_key/1" do
    test "loads private key from PEM binary", %{pem: pem, private_key: expected_key} do
      assert {:ok, loaded_key} = Auth.load_private_key(pem)
      assert loaded_key == expected_key
    end

    test "loads private key from PEM file", %{pem: pem, private_key: expected_key} do
      path = Path.join(System.tmp_dir!(), "test_rsa_key_#{:erlang.unique_integer([:positive])}.pem")
      File.write!(path, pem)
      
      try do
        assert {:ok, loaded_key} = Auth.load_private_key(path)
        assert loaded_key == expected_key
      after
        File.rm(path)
      end
    end

    test "returns error for invalid PEM" do
      assert {:error, :invalid_pem} = Auth.load_private_key("not a valid pem")
    end
  end

  describe "get_public_key/1" do
    test "extracts public key from private key", %{private_key: private_key} do
      {:RSAPrivateKey, _, modulus, public_exp, _, _, _, _, _, _, _} = private_key
      
      public_key = Auth.get_public_key(private_key)
      
      assert {:RSAPublicKey, ^modulus, ^public_exp} = public_key
    end
  end

  describe "sign_token/2" do
    test "produces valid signature", %{private_key: private_key} do
      token = :crypto.strong_rand_bytes(20)
      
      signature = Auth.sign_token(private_key, token)
      
      # Verify signature is 256 bytes (2048-bit key)
      assert byte_size(signature) == 256
      
      # Verify signature is valid using public key
      public_key = Auth.get_public_key(private_key)
      assert :public_key.verify(token, :sha, signature, public_key)
    end

    test "different tokens produce different signatures", %{private_key: private_key} do
      token1 = :crypto.strong_rand_bytes(20)
      token2 = :crypto.strong_rand_bytes(20)
      
      sig1 = Auth.sign_token(private_key, token1)
      sig2 = Auth.sign_token(private_key, token2)
      
      assert sig1 != sig2
    end
  end

  describe "encode_android_pubkey/1" do
    test "produces 524-byte output", %{private_key: private_key} do
      assert {:ok, encoded} = Auth.encode_android_pubkey(private_key)

      assert byte_size(encoded) == 524
    end

    test "has correct format structure", %{private_key: private_key} do
      assert {:ok, encoded} = Auth.encode_android_pubkey(private_key)

      <<modulus_size_words::little-32,
        _n0inv::little-32,
        _modulus::binary-size(256),
        _rr::binary-size(256),
        exponent::little-32>> = encoded

      # 2048-bit key = 64 32-bit words
      assert modulus_size_words == 64
      # Standard RSA exponent
      assert exponent == 65537
    end

    test "modulus matches private key", %{private_key: private_key} do
      {:RSAPrivateKey, _, expected_modulus, _, _, _, _, _, _, _, _} = private_key

      assert {:ok, encoded} = Auth.encode_android_pubkey(private_key)

      <<_modulus_size_words::little-32,
        _n0inv::little-32,
        modulus_bytes::binary-size(256),
        _rr::binary-size(256),
        _exponent::little-32>> = encoded

      # Decode modulus from little-endian bytes
      decoded_modulus = :binary.decode_unsigned(modulus_bytes, :little)

      assert decoded_modulus == expected_modulus
    end
  end

  describe "encode_pubkey_message/2" do
    test "produces base64 encoded message with suffix", %{private_key: private_key} do
      assert {:ok, message} = Auth.encode_pubkey_message(private_key)

      # Should end with user@host and null terminator
      assert String.ends_with?(message, " adbshell_ex@elixir\0")

      # Extract base64 part
      [base64_part, _rest] = String.split(message, " ", parts: 2)

      # Should be valid base64
      assert {:ok, decoded} = Base.decode64(base64_part)
      assert byte_size(decoded) == 524
    end

    test "uses custom user_host when provided", %{private_key: private_key} do
      assert {:ok, message} = Auth.encode_pubkey_message(private_key, "test@host")

      assert String.ends_with?(message, " test@host\0")
    end
  end
end

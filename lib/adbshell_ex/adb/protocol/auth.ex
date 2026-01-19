defmodule AdbShellEx.ADB.Protocol.Auth do
  @moduledoc """
  RSA authentication for ADB protocol.
  
  Uses Erlang :public_key and :crypto modules for:
  - Loading PEM-encoded RSA private keys
  - Signing authentication tokens
  - Encoding public keys in Android format
  """

  @type private_key :: :public_key.private_key()
  @type public_key :: :public_key.public_key()

  @doc "Load RSA private key from file path"
  @spec load_private_key_from_file(Path.t()) :: {:ok, private_key()} | {:error, term()}
  def load_private_key_from_file(path) when is_binary(path) do
    case File.read(path) do
      {:ok, pem} -> load_private_key_from_pem(pem)
      {:error, reason} -> {:error, {:file_read_error, reason}}
    end
  end

  @doc "Load RSA private key from PEM binary"
  @spec load_private_key_from_pem(binary()) :: {:ok, private_key()} | {:error, term()}
  def load_private_key_from_pem(pem) when is_binary(pem) do
    case :public_key.pem_decode(pem) do
      [{type, der, _}] ->
        {:ok, :public_key.pem_entry_decode({type, der, :not_encrypted})}

      [] ->
        {:error, :invalid_pem}
    end
  end

  @doc "Load RSA private key from PEM file path or PEM binary (auto-detect)"
  @spec load_private_key(Path.t() | binary()) :: {:ok, private_key()} | {:error, term()}
  def load_private_key(path_or_pem) when is_binary(path_or_pem) do
    if File.exists?(path_or_pem) do
      load_private_key_from_file(path_or_pem)
    else
      load_private_key_from_pem(path_or_pem)
    end
  end

  @doc "Extract public key from private key"
  @spec get_public_key(private_key()) :: public_key()
  def get_public_key({:RSAPrivateKey, _, modulus, public_exp, _, _, _, _, _, _, _}) do
    {:RSAPublicKey, modulus, public_exp}
  end

  @doc "Sign token with private key using SHA1 + PKCS1v15"
  @spec sign_token(private_key(), binary()) :: binary()
  def sign_token(private_key, token) do
    :public_key.sign(token, :sha, private_key)
  end

  @doc """
  Encode public key in Android format for AUTH_RSAPUBLICKEY message.
  
  Android format (524 bytes):
  - modulus_size_words: uint32 LE (64 for 2048-bit)
  - n0inv: uint32 LE (Montgomery parameter)
  - modulus: 256 bytes LE
  - rr: 256 bytes LE (Montgomery R^2)
  - exponent: uint32 LE
  
  Only 2048-bit keys are supported.
  """
  @spec encode_android_pubkey(private_key()) :: {:ok, binary()} | {:error, :key_too_large}
  def encode_android_pubkey(private_key) do
    {:RSAPublicKey, n, e} = get_public_key(private_key)

    # Convert to bytes (little-endian, 256 bytes for 2048-bit)
    n_bin = :binary.encode_unsigned(n)

    # Validate key size (2048-bit = 256 bytes)
    if byte_size(n_bin) > 256 do
      {:error, :key_too_large}
    else
      n_bytes = :binary.encode_unsigned(n, :little)
      n_bytes = pad_to_size(n_bytes, 256)

      # Calculate Montgomery parameters using fixed 2048 bits
      n0inv = compute_n0inv(n)
      rr = compute_rr_fixed(n)
      rr_bytes = :binary.encode_unsigned(rr, :little) |> pad_to_size(256)

      # modulus_size in 32-bit words (64 for 2048-bit key)
      modulus_size_words = 64

      {:ok,
       <<modulus_size_words::little-32, n0inv::little-32,
         n_bytes::binary-size(256), rr_bytes::binary-size(256),
         e::little-32>>}
    end
  end

  @doc "Encode public key for sending (base64 + user@host suffix)"
  @spec encode_pubkey_message(private_key(), String.t()) :: {:ok, binary()} | {:error, :key_too_large}
  def encode_pubkey_message(private_key, user_host \\ "adbshell_ex@elixir") do
    case encode_android_pubkey(private_key) do
      {:ok, android_key} ->
        {:ok, Base.encode64(android_key) <> " " <> user_host <> <<0>>}

      {:error, _} = error ->
        error
    end
  end

  # Helper: Compute n0inv = -1/N[0] mod 2^32
  defp compute_n0inv(n) do
    n0 = Bitwise.band(n, 0xFFFFFFFF)
    # Extended Euclidean algorithm for modular inverse
    inv = mod_inverse(n0, 0x100000000)
    Bitwise.band(-inv, 0xFFFFFFFF)
  end

  # Helper: Compute R^2 mod N with fixed 2048 bits for Android compatibility
  defp compute_rr_fixed(n) do
    # Android always uses 2048 bits for Montgomery parameters
    bits = 2048
    r = :crypto.mod_pow(2, bits * 2, n) |> :binary.decode_unsigned()
    r
  end

  # Extended Euclidean algorithm
  defp mod_inverse(a, m) do
    {g, x, _} = extended_gcd(a, m)
    if g == 1, do: rem(x + m, m), else: 0
  end

  defp extended_gcd(a, 0), do: {a, 1, 0}
  defp extended_gcd(a, b) do
    {g, x, y} = extended_gcd(b, rem(a, b))
    {g, y, x - div(a, b) * y}
  end

  defp pad_to_size(bin, size) when byte_size(bin) >= size, do: binary_part(bin, 0, size)
  defp pad_to_size(bin, size), do: bin <> :binary.copy(<<0>>, size - byte_size(bin))
end

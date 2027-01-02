using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace Ecosys.Windows.Security;

/// <summary>
/// Managed owner for the shared Rust Noise XX core. The transport must feed
/// complete handshake messages here and must not open app data until the Rust
/// session has been authorized and authenticated.
/// </summary>
public sealed class NativeNoise
{
    private const string Library = "ecosys_core";
    public const uint AbiVersion = 1;
    public const uint Initiator = 0;
    public const uint Responder = 1;
    private const int MaxPinnedKeys = 128;

    static NativeNoise()
    {
        var version = NativeMethods.AbiVersion();
        if (version != AbiVersion)
            throw new InvalidOperationException(
                $"Incompatible Ecosys Rust ABI: expected {AbiVersion}, received {version}.");
    }

    public GeneratedIdentity GenerateIdentity()
    {
        var publicKey = new byte[32];
        var privateKey = new byte[32];
        var result = NativeMethods.IdentityGenerate(publicKey, privateKey);
        if (result != 0)
        {
            CryptographicOperations.ZeroMemory(privateKey);
            throw CoreError("identity generation", result);
        }
        return new GeneratedIdentity(publicKey, privateKey);
    }

    public NoiseHandshake CreateHandshake(uint role, ReadOnlySpan<byte> privateKey)
    {
        if (role > Responder) throw new ArgumentOutOfRangeException(nameof(role));
        if (privateKey.Length != 32) throw new ArgumentException("Noise private keys must be 32 bytes.", nameof(privateKey));
        var key = privateKey.ToArray();
        try
        {
            var handle = NativeMethods.HandshakeNew(role, key, (nuint)key.Length);
            if (handle == IntPtr.Zero) throw new InvalidOperationException("Rust Noise handshake creation failed.");
            return new NoiseHandshake(handle);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
        }
    }

    internal static InvalidOperationException CoreError(string operation, int code) =>
        new($"Rust Noise {operation} failed (status {code}).");

    [StructLayout(LayoutKind.Sequential)]
    internal struct NativeBuffer
    {
        public IntPtr Data;
        public nuint Length;
    }

    internal static byte[] ConsumeBuffer(int status, NativeBuffer buffer, string operation)
    {
        try
        {
            if (status != 0) throw CoreError(operation, status);
            if (buffer.Length == 0) return [];
            if (buffer.Data == IntPtr.Zero || buffer.Length > int.MaxValue)
                throw new InvalidOperationException($"Rust Noise {operation} returned an invalid buffer.");
            var result = new byte[(int)buffer.Length];
            Marshal.Copy(buffer.Data, result, 0, result.Length);
            return result;
        }
        finally
        {
            if (buffer.Data != IntPtr.Zero)
                NativeMethods.BufferFree(buffer);
        }
    }

    internal static class NativeMethods
    {
        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_abi_version", CallingConvention = CallingConvention.Cdecl)]
        internal static extern uint AbiVersion();

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_identity_generate", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int IdentityGenerate([Out] byte[] publicKey, [Out] byte[] privateKey);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_handshake_new", CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr HandshakeNew(uint role, [In] byte[] privateKey, nuint privateKeyLength);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_handshake_is_finished", CallingConvention = CallingConvention.Cdecl)]
        internal static extern byte HandshakeIsFinished(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_handshake_write", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int HandshakeWrite(IntPtr handle, [In] byte[] payload, nuint payloadLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_handshake_read", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int HandshakeRead(IntPtr handle, [In] byte[] message, nuint messageLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_handshake_finish", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int HandshakeFinish(IntPtr handle, out IntPtr pending);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_handshake_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void HandshakeFree(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_pending_remote_static", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int PendingRemoteStatic(IntPtr handle, [Out] byte[] output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_pending_pairing_code", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int PendingPairingCode(IntPtr handle, out uint output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_pending_send_confirmation", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int PendingSendConfirmation(IntPtr handle, byte localConfirmed, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_pending_send_rejection", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int PendingSendRejection(IntPtr handle, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_pending_receive_confirmation", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int PendingReceiveConfirmation(IntPtr handle, [In] byte[] message, nuint messageLength);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_pending_authorize", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int PendingAuthorize(IntPtr handle, [In] byte[] pinnedKeys, nuint pinnedKeysLength, out IntPtr session);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_pending_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void PendingFree(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_remote_static", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int SessionRemoteStatic(IntPtr handle, [Out] byte[] output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_encrypt_frame", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int SessionEncryptFrame(IntPtr handle, [In] byte[] plaintext, nuint plaintextLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_decrypt_frame", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int SessionDecryptFrame(IntPtr handle, [In] byte[] frame, nuint frameLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_validate_message", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int SessionValidateMessage(IntPtr handle, [In] byte[] message, nuint messageLength);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_video_message", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeVideoMessage(
            [In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs,
            [In] byte[] messageType, nuint messageTypeLength,
            [In] byte[] payloadJson, nuint payloadJsonLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_text_message", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeTextMessage([In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs, [In] byte[] text, nuint textLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_delivery_receipt", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeDeliveryReceipt([In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs, [In] byte[] receivedId, nuint receivedIdLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_clipboard_set", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeClipboardSet([In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs, [In] byte[] text, nuint textLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_clipboard_state", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeClipboardState([In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs, byte enabled, uint maxChars, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_device_id_from_static_key", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int DeviceIdFromStaticKey([In] byte[] staticKey, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_file_offer", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeFileOffer(
            [In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs,
            [In] byte[] transferId, nuint transferIdLength, [In] byte[] fileName, nuint fileNameLength,
            ulong size, uint chunks, [In] byte[] sha256, nuint sha256Length, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_file_accept", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeFileAccept(
            [In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs,
            [In] byte[] transferId, nuint transferIdLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_file_accept_offset", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeFileAcceptOffset(
            [In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs,
            [In] byte[] transferId, nuint transferIdLength, uint offsetChunks, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_file_reject", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeFileReject(
            [In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs,
            [In] byte[] transferId, nuint transferIdLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_file_chunk", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeFileChunk(
            [In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs,
            [In] byte[] transferId, nuint transferIdLength, uint index,
            [In] byte[] data, nuint dataLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_file_complete", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeFileComplete(
            [In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs,
            [In] byte[] transferId, nuint transferIdLength,
            [In] byte[] sha256, nuint sha256Length, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_file_ack", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeFileAck(
            [In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs,
            [In] byte[] transferId, nuint transferIdLength, uint index, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_file_receiver_new", CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr FileReceiverNew(
            [In] byte[] transferId, nuint transferIdLength, [In] byte[] fileName, nuint fileNameLength,
            ulong size, uint chunks, [In] byte[] sha256, nuint sha256Length);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_file_receiver_accept", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int FileReceiverAccept(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_file_receiver_accept_chunk", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int FileReceiverAcceptChunk(IntPtr handle, uint index, [In] byte[] data, nuint dataLength);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_file_receiver_accept_chunk_ex", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int FileReceiverAcceptChunkEx(IntPtr handle, uint index, [In] byte[] data, nuint dataLength, out byte disposition);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_file_receiver_received_chunks", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int FileReceiverReceivedChunks(IntPtr handle, out uint chunks);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_file_receiver_finish", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int FileReceiverFinish(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_file_receiver_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void FileReceiverFree(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_track_outgoing_text", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int SessionTrackOutgoingText(IntPtr handle, [In] byte[] messageId, nuint messageIdLength);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_close", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void SessionClose(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void SessionFree(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_ble_writer_new", CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr BleWriterNew([In] byte[] frame, nuint frameLength);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_ble_writer_next", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int BleWriterNext(IntPtr handle, nuint maxPacket, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_ble_writer_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void BleWriterFree(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_ble_reassembler_new", CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr BleReassemblerNew();

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_ble_reassembler_push", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int BleReassemblerPush(IntPtr handle, [In] byte[] packet, nuint packetLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_ble_reassembler_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void BleReassemblerFree(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_buffer_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void BufferFree(NativeBuffer buffer);
    }

    public sealed class GeneratedIdentity : IDisposable
    {
        private byte[]? privateKey;
        public byte[] PublicKey { get; }

        internal GeneratedIdentity(byte[] publicKey, byte[] privateKey)
        {
            PublicKey = publicKey;
            this.privateKey = privateKey;
        }

        public T WithPrivateKey<T>(Func<byte[], T> action)
        {
            ArgumentNullException.ThrowIfNull(action);
            var key = privateKey ?? throw new ObjectDisposedException(nameof(GeneratedIdentity));
            return action(key);
        }

        public void Dispose()
        {
            var key = Interlocked.Exchange(ref privateKey, null);
            if (key is not null) CryptographicOperations.ZeroMemory(key);
            GC.SuppressFinalize(this);
        }

        ~GeneratedIdentity() => Dispose();
    }

    public sealed class NoiseHandshake : IDisposable
    {
        private IntPtr handle;
        internal NoiseHandshake(IntPtr handle) => this.handle = handle;

        public bool IsFinished => handle != IntPtr.Zero && NativeMethods.HandshakeIsFinished(handle) == 1;

        public byte[] Write(ReadOnlySpan<byte> payload)
        {
            var current = RequireHandle();
            var bytes = payload.ToArray();
            try
            {
                var status = NativeMethods.HandshakeWrite(current, bytes, (nuint)bytes.Length, out var output);
                return ConsumeBuffer(status, output, "handshake write");
            }
            catch
            {
                Dispose();
                throw;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
            }
        }

        public byte[] Read(ReadOnlySpan<byte> message)
        {
            var current = RequireHandle();
            var bytes = message.ToArray();
            try
            {
                var status = NativeMethods.HandshakeRead(current, bytes, (nuint)bytes.Length, out var output);
                return ConsumeBuffer(status, output, "handshake read");
            }
            catch
            {
                Dispose();
                throw;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
            }
        }

        public NoisePendingSession Finish()
        {
            var current = RequireHandle();
            handle = IntPtr.Zero; // Rust consumes the handshake handle on success or failure.
            var status = NativeMethods.HandshakeFinish(current, out var pending);
            if (status != 0) throw CoreError("handshake finish", status);
            if (pending == IntPtr.Zero) throw new InvalidOperationException("Rust returned an empty pending session.");
            return new NoisePendingSession(pending);
        }

        private IntPtr RequireHandle() =>
            handle != IntPtr.Zero ? handle : throw new ObjectDisposedException(nameof(NoiseHandshake));

        public void Dispose()
        {
            var current = Interlocked.Exchange(ref handle, IntPtr.Zero);
            if (current != IntPtr.Zero) NativeMethods.HandshakeFree(current);
            GC.SuppressFinalize(this);
        }

        ~NoiseHandshake() => Dispose();
    }

    public sealed class NoisePendingSession : IDisposable
    {
        private IntPtr handle;
        private readonly byte[] remoteStaticKey;
        public string PairingCode { get; }

        internal NoisePendingSession(IntPtr handle)
        {
            this.handle = handle;
            remoteStaticKey = new byte[32];
            try
            {
                var keyStatus = NativeMethods.PendingRemoteStatic(handle, remoteStaticKey);
                if (keyStatus != 0) throw CoreError("remote key read", keyStatus);
                var codeStatus = NativeMethods.PendingPairingCode(handle, out var code);
                if (codeStatus != 0) throw CoreError("pairing code read", codeStatus);
                PairingCode = $"{code / 10_000:D4} {code % 10_000:D4}";
            }
            catch
            {
                Dispose();
                throw;
            }
        }

        public byte[] RemoteStaticKey => remoteStaticKey.ToArray();

        public byte[] SendConfirmation(bool localUserConfirmed)
        {
            if (!localUserConfirmed)
            {
                Dispose();
                throw new InvalidOperationException("Local SAS approval was rejected; the pending Noise session was closed.");
            }

            var current = RequireHandle();
            var status = NativeMethods.PendingSendConfirmation(current, 1, out var output);
            try
            {
                return ConsumeBuffer(status, output, "pair confirmation");
            }
            catch
            {
                Dispose();
                throw;
            }
        }

        public byte[] SendRejection()
        {
            var current = RequireHandle();
            var status = NativeMethods.PendingSendRejection(current, out var output);
            try
            {
                return ConsumeBuffer(status, output, "pair rejection");
            }
            catch
            {
                Dispose();
                throw;
            }
        }

        public void ReceiveConfirmation(ReadOnlySpan<byte> message)
        {
            var current = RequireHandle();
            var bytes = message.ToArray();
            try
            {
                var status = NativeMethods.PendingReceiveConfirmation(current, bytes, (nuint)bytes.Length);
                if (status != 0) throw CoreError("remote pair confirmation", status);
            }
            catch
            {
                Dispose();
                throw;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
            }
        }

        public NoiseSecureSession Authorize(ReadOnlySpan<byte> pinnedKeysFlat)
        {
            var current = RequireHandle();
            if (pinnedKeysFlat.Length % 32 != 0 || pinnedKeysFlat.Length > 32 * MaxPinnedKeys)
                throw new ArgumentException("Pinned Noise keys must contain up to 128 complete 32-byte keys.", nameof(pinnedKeysFlat));
            var pins = pinnedKeysFlat.ToArray();
            handle = IntPtr.Zero; // Rust consumes the pending handle for this valid request.
            try
            {
                var status = NativeMethods.PendingAuthorize(current, pins, (nuint)pins.Length, out var session);
                if (status != 0) throw CoreError("peer authorization", status);
                if (session == IntPtr.Zero) throw new InvalidOperationException("Rust returned an empty secure session.");
                return new NoiseSecureSession(session);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(pins);
            }
        }

        /// <summary>
        /// Authorizes against the protected Windows pin list and persists the
        /// authenticated remote static key before returning a usable session.
        /// If persistence fails, the newly authorized Rust session is closed.
        /// </summary>
        public NoiseSecureSession Authorize(NoiseIdentityStore identityStore)
        {
            ArgumentNullException.ThrowIfNull(identityStore);
            byte[] pins;
            try
            {
                pins = identityStore.LoadTrustedKeysFlat();
            }
            catch
            {
                // A missing/corrupt trust record must abort this pending handshake.
                Dispose();
                throw;
            }

            try
            {
                var session = Authorize(pins);
                byte[]? remoteKey = null;
                try
                {
                    remoteKey = session.RemoteStaticKey;
                    identityStore.RememberTrustedKey(remoteKey);
                    return session;
                }
                catch
                {
                    session.Close();
                    throw;
                }
                finally
                {
                    if (remoteKey is not null)
                        CryptographicOperations.ZeroMemory(remoteKey);
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(pins);
            }
        }

        private IntPtr RequireHandle() =>
            handle != IntPtr.Zero ? handle : throw new ObjectDisposedException(nameof(NoisePendingSession));

        public void Dispose()
        {
            var current = Interlocked.Exchange(ref handle, IntPtr.Zero);
            if (current != IntPtr.Zero) NativeMethods.PendingFree(current);
            CryptographicOperations.ZeroMemory(remoteStaticKey);
            GC.SuppressFinalize(this);
        }

        ~NoisePendingSession() => Dispose();
    }

    /// <summary>Encodes one bounded `video.*` envelope with a Rust-validated payload.</summary>
    public static byte[] EncodeVideoMessage(byte[] localPublicKey, string messageId, long timestampMs, string messageType, string payloadJson)
    {
        var id = Encoding.UTF8.GetBytes(messageId);
        var type = Encoding.UTF8.GetBytes(messageType);
        var payload = Encoding.UTF8.GetBytes(payloadJson);
        var status = NativeMethods.EncodeVideoMessage(
            localPublicKey, id, (nuint)id.Length, timestampMs,
            type, (nuint)type.Length, payload, (nuint)payload.Length, out var output);
        return ConsumeBuffer(status, output, "video message encoding");
    }

    public static byte[] EncodeTextMessage(byte[] localPublicKey, string messageId, long timestampMs, string text)
    {
        ArgumentNullException.ThrowIfNull(localPublicKey);
        if (localPublicKey.Length != 32) throw new ArgumentException("Noise public keys must be 32 bytes.", nameof(localPublicKey));
        var id = Encoding.UTF8.GetBytes(messageId);
        var body = Encoding.UTF8.GetBytes(text);
        try
        {
            var status = NativeMethods.EncodeTextMessage(localPublicKey, id, (nuint)id.Length, timestampMs, body, (nuint)body.Length, out var output);
            return ConsumeBuffer(status, output, "text envelope encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(body);
        }
    }

    public static byte[] EncodeDeliveryReceipt(byte[] localPublicKey, string messageId, long timestampMs, string receivedId)
    {
        ArgumentNullException.ThrowIfNull(localPublicKey);
        if (localPublicKey.Length != 32) throw new ArgumentException("Noise public keys must be 32 bytes.", nameof(localPublicKey));
        var id = Encoding.UTF8.GetBytes(messageId);
        var received = Encoding.UTF8.GetBytes(receivedId);
        try
        {
            var status = NativeMethods.EncodeDeliveryReceipt(localPublicKey, id, (nuint)id.Length, timestampMs, received, (nuint)received.Length, out var output);
            return ConsumeBuffer(status, output, "receipt envelope encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(received);
        }
    }

    /// <summary>Encodes one bounded clipboard.set envelope with a Rust-computed hash and byte count.</summary>
    public static byte[] EncodeClipboardSet(byte[] localPublicKey, string messageId, long timestampMs, string text)
    {
        ArgumentNullException.ThrowIfNull(localPublicKey);
        if (localPublicKey.Length != 32) throw new ArgumentException("Noise public keys must be 32 bytes.", nameof(localPublicKey));
        var id = Encoding.UTF8.GetBytes(messageId);
        var body = Encoding.UTF8.GetBytes(text);
        try
        {
            var status = NativeMethods.EncodeClipboardSet(localPublicKey, id, (nuint)id.Length, timestampMs, body, (nuint)body.Length, out var output);
            return ConsumeBuffer(status, output, "clipboard set encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(body);
        }
    }

    /// <summary>Encodes one clipboard.state consent/capability announcement.</summary>
    public static byte[] EncodeClipboardState(byte[] localPublicKey, string messageId, long timestampMs, bool enabled, int maxChars)
    {
        ArgumentNullException.ThrowIfNull(localPublicKey);
        if (localPublicKey.Length != 32) throw new ArgumentException("Noise public keys must be 32 bytes.", nameof(localPublicKey));
        if (maxChars < 0 || maxChars > 65_536) throw new ArgumentOutOfRangeException(nameof(maxChars));
        var id = Encoding.UTF8.GetBytes(messageId);
        try
        {
            var status = NativeMethods.EncodeClipboardState(
                localPublicKey, id, (nuint)id.Length, timestampMs,
                enabled ? (byte)1 : (byte)0, (uint)maxChars, out var output);
            return ConsumeBuffer(status, output, "clipboard state encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
        }
    }

    /// <summary>
    /// Derives the protocol `noise-...` device ID from a 32-byte Noise static
    /// public key. The ID comes from the shared Rust core so the platform never
    /// reimplements the key-to-ID mapping.
    /// </summary>
    public static string DeriveDeviceId(byte[] staticKey)
    {
        ArgumentNullException.ThrowIfNull(staticKey);
        if (staticKey.Length != 32) throw new ArgumentException("Noise public keys must be 32 bytes.", nameof(staticKey));
        var status = NativeMethods.DeviceIdFromStaticKey(staticKey, out var output);
        var encoded = ConsumeBuffer(status, output, "device id derivation");
        try
        {
            var sender = Encoding.UTF8.GetString(encoded);
            if (sender.Length != 70 || !sender.StartsWith("noise-", StringComparison.Ordinal))
                throw new InvalidOperationException("Rust returned an invalid device ID.");
            foreach (var character in sender.AsSpan(6))
            {
                if (!(character is >= '0' and <= '9' or >= 'a' and <= 'f'))
                    throw new InvalidOperationException("Rust returned an invalid device ID.");
            }
            return sender;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(encoded);
        }
    }

    private static byte[] RequireFileKey(byte[] localPublicKey)
    {
        ArgumentNullException.ThrowIfNull(localPublicKey);
        if (localPublicKey.Length != 32)
            throw new ArgumentException("Noise public keys must be 32 bytes.", nameof(localPublicKey));
        return localPublicKey;
    }

    public static byte[] EncodeFileOffer(
        byte[] localPublicKey, string messageId, long timestampMs,
        string transferId, string fileName, ulong size, uint chunks, string sha256)
    {
        RequireFileKey(localPublicKey);
        var id = Encoding.UTF8.GetBytes(messageId);
        var transfer = Encoding.UTF8.GetBytes(transferId);
        var name = Encoding.UTF8.GetBytes(fileName);
        var digest = Encoding.UTF8.GetBytes(sha256);
        try
        {
            var status = NativeMethods.EncodeFileOffer(
                localPublicKey, id, (nuint)id.Length, timestampMs,
                transfer, (nuint)transfer.Length, name, (nuint)name.Length,
                size, chunks, digest, (nuint)digest.Length, out var output);
            return ConsumeBuffer(status, output, "file offer encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(transfer);
            CryptographicOperations.ZeroMemory(name);
            CryptographicOperations.ZeroMemory(digest);
        }
    }

    public static byte[] EncodeFileAccept(byte[] localPublicKey, string messageId, long timestampMs, string transferId)
    {
        RequireFileKey(localPublicKey);
        var id = Encoding.UTF8.GetBytes(messageId);
        var transfer = Encoding.UTF8.GetBytes(transferId);
        try
        {
            var status = NativeMethods.EncodeFileAccept(
                localPublicKey, id, (nuint)id.Length, timestampMs,
                transfer, (nuint)transfer.Length, out var output);
            return ConsumeBuffer(status, output, "file accept encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(transfer);
        }
    }

    /// <summary>Accepts an offer and tells the sender to continue at the persisted chunk offset.</summary>
    public static byte[] EncodeFileAcceptOffset(
        byte[] localPublicKey, string messageId, long timestampMs, string transferId, uint offsetChunks)
    {
        RequireFileKey(localPublicKey);
        var id = Encoding.UTF8.GetBytes(messageId);
        var transfer = Encoding.UTF8.GetBytes(transferId);
        try
        {
            var status = NativeMethods.EncodeFileAcceptOffset(
                localPublicKey, id, (nuint)id.Length, timestampMs,
                transfer, (nuint)transfer.Length, offsetChunks, out var output);
            return ConsumeBuffer(status, output, "file accept encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(transfer);
        }
    }

    public static byte[] EncodeFileReject(byte[] localPublicKey, string messageId, long timestampMs, string transferId)
    {
        RequireFileKey(localPublicKey);
        var id = Encoding.UTF8.GetBytes(messageId);
        var transfer = Encoding.UTF8.GetBytes(transferId);
        try
        {
            var status = NativeMethods.EncodeFileReject(
                localPublicKey, id, (nuint)id.Length, timestampMs,
                transfer, (nuint)transfer.Length, out var output);
            return ConsumeBuffer(status, output, "file reject encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(transfer);
        }
    }

    public static byte[] EncodeFileAck(
        byte[] localPublicKey, string messageId, long timestampMs, string transferId, uint index)
    {
        RequireFileKey(localPublicKey);
        var id = Encoding.UTF8.GetBytes(messageId);
        var transfer = Encoding.UTF8.GetBytes(transferId);
        try
        {
            var status = NativeMethods.EncodeFileAck(
                localPublicKey, id, (nuint)id.Length, timestampMs,
                transfer, (nuint)transfer.Length, index, out var output);
            return ConsumeBuffer(status, output, "file ack encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(transfer);
        }
    }

    public static byte[] EncodeFileChunk(
        byte[] localPublicKey, string messageId, long timestampMs,
        string transferId, uint index, ReadOnlySpan<byte> data)
    {
        RequireFileKey(localPublicKey);
        var id = Encoding.UTF8.GetBytes(messageId);
        var transfer = Encoding.UTF8.GetBytes(transferId);
        var copy = data.ToArray();
        try
        {
            var status = NativeMethods.EncodeFileChunk(
                localPublicKey, id, (nuint)id.Length, timestampMs,
                transfer, (nuint)transfer.Length, index, copy, (nuint)copy.Length, out var output);
            return ConsumeBuffer(status, output, "file chunk encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(transfer);
            CryptographicOperations.ZeroMemory(copy);
        }
    }

    public static byte[] EncodeFileComplete(
        byte[] localPublicKey, string messageId, long timestampMs, string transferId, string sha256)
    {
        RequireFileKey(localPublicKey);
        var id = Encoding.UTF8.GetBytes(messageId);
        var transfer = Encoding.UTF8.GetBytes(transferId);
        var digest = Encoding.UTF8.GetBytes(sha256);
        try
        {
            var status = NativeMethods.EncodeFileComplete(
                localPublicKey, id, (nuint)id.Length, timestampMs,
                transfer, (nuint)transfer.Length, digest, (nuint)digest.Length, out var output);
            return ConsumeBuffer(status, output, "file completion encoding");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(id);
            CryptographicOperations.ZeroMemory(transfer);
            CryptographicOperations.ZeroMemory(digest);
        }
    }

    /// <summary>Creates a consent-gated Rust receiver for an already validated offer.</summary>
    public static FileReceiverHandle CreateFileReceiver(
        string transferId, string fileName, ulong size, uint chunks, string sha256)
    {
        var transfer = Encoding.UTF8.GetBytes(transferId);
        var name = Encoding.UTF8.GetBytes(fileName);
        var digest = Encoding.UTF8.GetBytes(sha256);
        var handle = NativeMethods.FileReceiverNew(
            transfer, (nuint)transfer.Length, name, (nuint)name.Length,
            size, chunks, digest, (nuint)digest.Length);
        if (handle == IntPtr.Zero)
            throw new InvalidDataException("Das Dateiangebot ist ungültig.");
        return new FileReceiverHandle(handle);
    }

    /// <summary>Owns a consent-gated Rust file receiver handle.</summary>
    public sealed class FileReceiverHandle : IDisposable
    {
        private IntPtr handle;
        internal FileReceiverHandle(IntPtr handle) => this.handle = handle;

        public void Accept()
        {
            ThrowIfFailed(NativeMethods.FileReceiverAccept(RequireHandle()), "file accept");
        }

        /// <summary>
        /// Validates and hashes one chunk through Rust. Returns true when the bytes
        /// are new and must be written, false for an exact retransmission of the last
        /// chunk that must only be acknowledged again.
        /// </summary>
        public bool AcceptChunk(uint index, ReadOnlySpan<byte> data)
        {
            var copy = data.ToArray();
            try
            {
                var status = NativeMethods.FileReceiverAcceptChunkEx(
                    RequireHandle(), index, copy, (nuint)copy.Length, out var disposition);
                ThrowIfFailed(status, "file chunk");
                return disposition == 0;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(copy);
            }
        }

        /// <summary>Number of chunks accepted so far (the resume offset).</summary>
        public uint ReceivedChunks()
        {
            ThrowIfFailed(
                NativeMethods.FileReceiverReceivedChunks(RequireHandle(), out var chunks), "file progress");
            return chunks;
        }

        public void Finish()
        {
            ThrowIfFailed(NativeMethods.FileReceiverFinish(RequireHandle()), "file verification");
        }

        private static void ThrowIfFailed(int status, string operation)
        {
            if (status != 0) throw CoreError(operation, status);
        }

        private IntPtr RequireHandle() =>
            handle != IntPtr.Zero ? handle : throw new ObjectDisposedException(nameof(FileReceiverHandle));

        public void Dispose()
        {
            var current = Interlocked.Exchange(ref handle, IntPtr.Zero);
            if (current != IntPtr.Zero) NativeMethods.FileReceiverFree(current);
            GC.SuppressFinalize(this);
        }

        ~FileReceiverHandle() => Dispose();
    }

    /// <summary>
    /// Splits one complete encrypted Noise frame into ATT-sized BLE packets.
    /// Transport-only framing; decryption and authentication happen after reassembly.
    /// </summary>
    public sealed class BleFrameWriter : IDisposable
    {
        private IntPtr handle;
        private BleFrameWriter(IntPtr handle) => this.handle = handle;

        public static BleFrameWriter Create(ReadOnlySpan<byte> frame)
        {
            var copy = frame.ToArray();
            try
            {
                var created = NativeMethods.BleWriterNew(copy, (nuint)copy.Length);
                if (created == IntPtr.Zero)
                    throw new InvalidDataException("Die BLE-Rahmenlänge ist ungültig.");
                return new BleFrameWriter(created);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(copy);
            }
        }

        /// <summary>Next packet, or null when the full frame was emitted.</summary>
        public byte[]? NextPacket(int maxPacket)
        {
            if (maxPacket < 4 || maxPacket > 4096)
                throw new ArgumentOutOfRangeException(nameof(maxPacket));
            var status = NativeMethods.BleWriterNext(RequireHandle(), (nuint)maxPacket, out var output);
            var packet = ConsumeBuffer(status, output, "BLE fragmentation");
            return packet.Length == 0 ? null : packet;
        }

        private IntPtr RequireHandle() =>
            handle != IntPtr.Zero ? handle : throw new ObjectDisposedException(nameof(BleFrameWriter));

        public void Dispose()
        {
            var current = Interlocked.Exchange(ref handle, IntPtr.Zero);
            if (current != IntPtr.Zero) NativeMethods.BleWriterFree(current);
            GC.SuppressFinalize(this);
        }

        ~BleFrameWriter() => Dispose();
    }

    /// <summary>
    /// Reassembles ordered BLE packets into one frame. The returned frame is
    /// still ciphertext and must be authenticated by the Noise session.
    /// </summary>
    public sealed class BleFrameReassembler : IDisposable
    {
        private IntPtr handle;

        public BleFrameReassembler()
        {
            handle = NativeMethods.BleReassemblerNew();
            if (handle == IntPtr.Zero)
                throw new InvalidOperationException("BLE-Reassembler konnte nicht erstellt werden.");
        }

        /// <summary>Returns the completed frame, or null while more fragments are needed.</summary>
        public byte[]? Push(ReadOnlySpan<byte> packet)
        {
            if (packet.IsEmpty)
                throw new InvalidDataException("BLE-Paket ist leer.");
            var copy = packet.ToArray();
            try
            {
                var status = NativeMethods.BleReassemblerPush(RequireHandle(), copy, (nuint)copy.Length, out var output);
                var frame = ConsumeBuffer(status, output, "BLE reassembly");
                return frame.Length == 0 ? null : frame;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(copy);
            }
        }

        private IntPtr RequireHandle() =>
            handle != IntPtr.Zero ? handle : throw new ObjectDisposedException(nameof(BleFrameReassembler));

        public void Dispose()
        {
            var current = Interlocked.Exchange(ref handle, IntPtr.Zero);
            if (current != IntPtr.Zero) NativeMethods.BleReassemblerFree(current);
            GC.SuppressFinalize(this);
        }

        ~BleFrameReassembler() => Dispose();
    }

    public sealed class NoiseSecureSession : IDisposable
    {
        private IntPtr handle;
        internal NoiseSecureSession(IntPtr handle) => this.handle = handle;

        public byte[] RemoteStaticKey
        {
            get
            {
                var key = new byte[32];
                var status = NativeMethods.SessionRemoteStatic(RequireHandle(), key);
                if (status != 0) throw CoreError("session identity read", status);
                return key;
            }
        }

        public byte[] EncryptFrame(ReadOnlySpan<byte> plaintext)
        {
            var bytes = plaintext.ToArray();
            try
            {
                var status = NativeMethods.SessionEncryptFrame(RequireHandle(), bytes, (nuint)bytes.Length, out var output);
                return ConsumeBuffer(status, output, "frame encryption");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
            }
        }

        public byte[] DecryptFrame(ReadOnlySpan<byte> frame)
        {
            var bytes = frame.ToArray();
            try
            {
                var status = NativeMethods.SessionDecryptFrame(RequireHandle(), bytes, (nuint)bytes.Length, out var output);
                return ConsumeBuffer(status, output, "frame decryption");
            }
            catch
            {
                Close();
                throw;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
            }
        }

        public void RecordOutgoingText(string messageId)
        {
            var bytes = Encoding.UTF8.GetBytes(messageId);
            var status = NativeMethods.SessionTrackOutgoingText(RequireHandle(), bytes, (nuint)bytes.Length);
            if (status != 0) throw CoreError("delivery tracking", status);
        }

        public bool ValidateMessage(ReadOnlySpan<byte> message)
        {
            var bytes = message.ToArray();
            try
            {
                return NativeMethods.SessionValidateMessage(RequireHandle(), bytes, (nuint)bytes.Length) == 0;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
            }
        }

        private IntPtr RequireHandle() =>
            handle != IntPtr.Zero ? handle : throw new ObjectDisposedException(nameof(NoiseSecureSession));

        public void Close()
        {
            var current = Interlocked.Exchange(ref handle, IntPtr.Zero);
            if (current != IntPtr.Zero)
            {
                NativeMethods.SessionClose(current);
                NativeMethods.SessionFree(current);
            }
            GC.SuppressFinalize(this);
        }

        public void Dispose() => Close();
        ~NoiseSecureSession() => Close();
    }
}

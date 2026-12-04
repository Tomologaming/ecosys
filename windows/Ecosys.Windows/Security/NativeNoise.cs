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

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_text_message", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeTextMessage([In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs, [In] byte[] text, nuint textLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_encode_delivery_receipt", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int EncodeDeliveryReceipt([In] byte[] localKey, [In] byte[] messageId, nuint messageIdLength, long timestampMs, [In] byte[] receivedId, nuint receivedIdLength, out NativeBuffer output);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_track_outgoing_text", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int SessionTrackOutgoingText(IntPtr handle, [In] byte[] messageId, nuint messageIdLength);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_close", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void SessionClose(IntPtr handle);

        [DllImport("ecosys_core", EntryPoint = "ecosys_windows_session_free", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void SessionFree(IntPtr handle);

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

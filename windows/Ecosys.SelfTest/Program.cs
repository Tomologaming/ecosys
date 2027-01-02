using System.Diagnostics;
using System.Text.Json;
using System.Text;
using System.Security.Cryptography;
using Ecosys.Windows.Camera;
using Ecosys.Windows.Nfc;
using Ecosys.Windows.Protocol;
using Ecosys.Windows.Security;
using Ecosys.Windows.Sync;
using Ecosys.Windows.Transport;
using Ecosys.Windows.UI;

// Behavioural checks for the pieces of the Windows client that do not need a
// Bluetooth peer: clipboard rules, envelope shape and payload parsing.
// Exits non-zero when a check fails so CI and local runs can gate on it.

var failures = 0;

// --------------------------------------------------------------- entry point
var windowsEntryPoint = typeof(EcosysForm).Assembly.EntryPoint;
Check("Windows entry point is STA (file dialogs and clipboard need a single-threaded apartment)",
    windowsEntryPoint is not null &&
    windowsEntryPoint.IsDefined(typeof(STAThreadAttribute), false));

// ---------------------------------------------------------- design tokens
Check("primary text meets AA contrast on the page",
    Theme.ContrastRatio(Theme.Ink, Theme.Page) >= 4.5);
Check("primary text meets AA contrast on cards",
    Theme.ContrastRatio(Theme.Ink, Theme.Card) >= 4.5);
Check("secondary text meets AA contrast on cards",
    Theme.ContrastRatio(Theme.Muted, Theme.Card) >= 4.5);
Check("tertiary text meets AA contrast on the page",
    Theme.ContrastRatio(Theme.Faint, Theme.Page) >= 4.5);
Check("accent button text meets AA contrast",
    Theme.ContrastRatio(Theme.AccentText, Theme.Accent) >= 4.5);
Check("success pill text meets AA contrast",
    Theme.ContrastRatio(Theme.Accent, Theme.AccentSoft) >= 4.5);
Check("warning pill text meets AA contrast",
    Theme.ContrastRatio(Theme.Warning, Theme.WarningSurface) >= 4.5);
Check("error pill text meets AA contrast",
    Theme.ContrastRatio(Theme.Danger, Theme.DangerSurface) >= 4.5);
Check("control outlines meet non-text AA contrast on cards",
    Theme.ContrastRatio(Theme.LineStrong, Theme.Card) >= 3.0);
Check("control outlines meet non-text AA contrast on surfaces",
    Theme.ContrastRatio(Theme.LineStrong, Theme.Surface) >= 3.0);
Check("control outlines meet non-text AA contrast on the page",
    Theme.ContrastRatio(Theme.LineStrong, Theme.Page) >= 3.0);

// ------------------------------------------------------- friendly messages
var scanError = UserMessages.ForScan(new InvalidOperationException("raw transport detail"));
Check("scan errors get a human heading", scanError.Title == "Bluetooth-Suche nicht möglich");
Check("scan errors keep technical detail out of the main message",
    !scanError.Message.Contains("raw transport detail", StringComparison.Ordinal) &&
    scanError.Detail == "raw transport detail");
var throttled = UserMessages.ForConnect(new InvalidOperationException(
    "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten."));
Check("pairing throttling gets a wait message", throttled.Title == "Zu viele Versuche");
var timeout = UserMessages.ForConnect(new TimeoutException("connect timed out"));
Check("connection timeouts get a reachability message", timeout.Title == "Gerät antwortet nicht");
var tooLong = UserMessages.ForSend(new InvalidDataException("payload too large"));
Check("oversized messages get a length message", tooLong.Title == "Nachricht zu lang");

// ------------------------------------------------------- pairing rate limit
var rateLimitPeer = "selftest-" + Guid.NewGuid().ToString("N");
var rateLimitStart = Stopwatch.GetTimestamp();
for (var attempt = 0; attempt < 5; attempt++)
    Check($"pairing attempt {attempt + 1} is allowed",
        PairingAttemptLimiter.TryAcquire(rateLimitPeer, rateLimitStart + attempt));
Check("sixth pairing attempt for the same peer is throttled",
    !PairingAttemptLimiter.TryAcquire(rateLimitPeer, rateLimitStart + 5));
Check("a different peer has an independent pairing budget",
    PairingAttemptLimiter.TryAcquire(rateLimitPeer + "-other", rateLimitStart + 5));
Check("pairing attempt is allowed again after the ten-minute window",
    PairingAttemptLimiter.TryAcquire(rateLimitPeer, rateLimitStart + (long)(Stopwatch.Frequency * 601d)));

// ------------------------------------------------------------- file rules
const string emptySha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
Check("file transfer accepts a valid offer",
    FileTransferRules.TryCreateOffer("t-1", "bericht.pdf", 32768, 1, emptySha, out var validOffer) &&
    validOffer is not null && FileTransferRules.IsValidOffer(validOffer));
Check("file transfer rejects a wrong chunk count",
    !FileTransferRules.TryCreateOffer("t-1", "bericht.pdf", 32769, 1, emptySha, out _));
Check("file transfer rejects oversized and negative files",
    !FileTransferRules.TryCreateOffer("t-1", "bericht.pdf", FileTransferRules.MaxFileBytes + 1, 3201, emptySha, out _) &&
    !FileTransferRules.TryCreateOffer("t-1", "bericht.pdf", -1, 0, emptySha, out _));
Check("file transfer chunk count is exact",
    FileTransferRules.ChunkCount(0) == 0 &&
    FileTransferRules.ChunkCount(1) == 1 &&
    FileTransferRules.ChunkCount(32768) == 1 &&
    FileTransferRules.ChunkCount(32769) == 2 &&
    FileTransferRules.ChunkCount(FileTransferRules.MaxFileBytes) == 3200);
Check("file transfer rejects unsafe names",
    !FileTransferRules.IsValidFileName("../x.txt") &&
    !FileTransferRules.IsValidFileName(".hidden") &&
    !FileTransferRules.IsValidFileName("a/b.txt") &&
    !FileTransferRules.IsValidFileName("a\\b.txt") &&
    !FileTransferRules.IsValidFileName("a:b.txt") &&
    !FileTransferRules.IsValidFileName(" ") &&
    !FileTransferRules.IsValidFileName(new string('ä', 128)) &&
    FileTransferRules.IsValidFileName("Bericht 2026.pdf"));
Check("file transfer validates identifiers and digests",
    FileTransferRules.IsValidTransferId("t-1:a.b_c") &&
    !FileTransferRules.IsValidTransferId("bad id") &&
    !FileTransferRules.IsValidTransferId(new string('a', 129)) &&
    FileTransferRules.IsValidSha256(emptySha) &&
    !FileTransferRules.IsValidSha256(emptySha.ToUpperInvariant()) &&
    !FileTransferRules.IsValidSha256("abc"));
Check("file transfer decodes canonical Base64 only",
    FileTransferRules.TryDecodeChunk("AQID", out var chunkBytes) &&
    chunkBytes is not null && chunkBytes.SequenceEqual(new byte[] { 1, 2, 3 }) &&
    !FileTransferRules.TryDecodeChunk("AQID\n", out _) &&
    !FileTransferRules.TryDecodeChunk("not base64!", out _) &&
    !FileTransferRules.TryDecodeChunk("AB==", out _) &&
    !FileTransferRules.TryDecodeChunk("", out _) &&
    !FileTransferRules.TryDecodeChunk(Convert.ToBase64String(new byte[FileTransferRules.ChunkBytes + 1]), out _));
Check("file size formatting is stable",
    FileTransferRules.FormatSize(0) == "0 Bytes" &&
    FileTransferRules.FormatSize(1536) == "1,5 KB" &&
    FileTransferRules.FormatSize(1024 * 1024) == "1,0 MB");
Check("peer file names become safe local names",
    FileTransferRules.SafeLocalFileName("bericht.pdf") == "bericht.pdf" &&
    FileTransferRules.SafeLocalFileName("CON") == "_CON" &&
    FileTransferRules.SafeLocalFileName("aux.txt") == "_aux.txt" &&
    FileTransferRules.SafeLocalFileName("../a:b?.txt") == "_a_b_.txt" &&
    FileTransferRules.SafeLocalFileName("name. ") == "name" &&
    FileTransferRules.SafeLocalFileName("...") == "Datei");
var longLocalName = FileTransferRules.SafeLocalFileName(new string('x', 200) + ".txt");
Check("long peer names are truncated safely",
    longLocalName.Length <= 124 && longLocalName.EndsWith(".txt", StringComparison.Ordinal));
var usedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
{
    Path.Combine("Empfang", "foto.jpg"),
    Path.Combine("Empfang", "foto (1).jpg")
};
Check("received files never overwrite an existing file",
    FileTransferRules.NonCollidingPath("Empfang", "foto.jpg", usedNames.Contains) ==
    Path.Combine("Empfang", "foto (2).jpg"));

// ------------------------------------------------------- file resume store
var resumeRoot = Path.Combine(Path.GetTempPath(), "ecosys-selftest-" + Guid.NewGuid().ToString("N"));
var resumeQuarantine = Path.Combine(resumeRoot, "Quarantine");
var resumeStore = new TransferResumeStore(resumeQuarantine, Path.Combine(resumeRoot, "Resume"));
var resumeSender = "noise-" + new string('a', 64);
var foreignSender = "noise-" + new string('b', 64);
var resumeOfferOk = FileTransferRules.TryCreateOffer("t-resume", "bericht.pdf", 65536, 2, emptySha, out var resumeOffer);
var resumePartial = Path.Combine(resumeQuarantine, "partial.part");
Directory.CreateDirectory(resumeQuarantine);
File.WriteAllBytes(resumePartial, new byte[FileTransferRules.ChunkBytes]);
var resumeNow = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
var resumeRecord = new IncomingResumeRecord
{
    TransferId = "t-resume",
    FileName = "bericht.pdf",
    Size = 65536,
    Chunks = 2,
    Sha256 = emptySha,
    ReceivedChunks = 1,
    SenderId = resumeSender,
    PartialPath = resumePartial,
    UpdatedAtMs = resumeNow
};
Check("resume record validates and matches the bound device, transfer ID and file",
    resumeOfferOk && resumeOffer is not null &&
    resumeStore.ValidateIncoming(resumeRecord, resumeOffer) &&
    resumeRecord.MatchesOffer(resumeOffer!, resumeSender) &&
    !resumeRecord.MatchesOffer(resumeOffer!, foreignSender) &&
    resumeRecord.BytesReceived == FileTransferRules.ChunkBytes &&
    !resumeStore.IsContainedPartialPath(Path.Combine(resumeRoot, "outside.part")) &&
    resumeStore.IsContainedPartialPath(resumePartial) &&
    TransferResumeStore.IsValidSenderId(resumeSender) &&
    !TransferResumeStore.IsValidSenderId("device-1"));
resumeStore.SaveIncoming(resumeRecord);
Check("resume store persists and reloads a partial record",
    resumeStore.FindIncoming("t-resume") is { ReceivedChunks: 1 } reloaded &&
    reloaded.PartialPath == resumePartial &&
    resumeStore.PartialFileMatches(reloaded) &&
    resumeStore.ListIncoming().Count == 1);
var changedSize = FileTransferRules.TryCreateOffer("t-resume", "bericht.pdf", 65537, 3, emptySha, out var changedOffer) &&
    changedOffer is not null && !resumeRecord.MatchesOffer(changedOffer, resumeSender);
Check("changed size or digest never matches a saved partial",
    changedSize &&
    !resumeRecord.MatchesOffer(new IncomingFileOffer("t-resume", "bericht.pdf", 65536, 2, new string('0', 64)), resumeSender));
var outgoingRecord = new OutgoingResumeRecord
{
    TransferId = "t-send-resume",
    FilePath = resumePartial,
    FileName = "bericht.pdf",
    Size = 65536,
    Chunks = 2,
    Sha256 = emptySha,
    SenderId = resumeSender,
    ConfirmedChunks = 1,
    UpdatedAtMs = resumeNow
};
resumeStore.SaveOutgoing(outgoingRecord);
Check("resume store finds an interrupted outgoing job for the same file and peer",
    resumeStore.FindOutgoingForFile(resumePartial, 65536, emptySha, resumeSender)?.TransferId == "t-send-resume" &&
    resumeStore.FindOutgoingForFile(resumePartial, 65536, emptySha, foreignSender) is null &&
    !resumeStore.ValidateOutgoing(new OutgoingResumeRecord
    {
        TransferId = "t-send-resume", FilePath = resumePartial, FileName = "bericht.pdf", Size = 65536,
        Chunks = 3, Sha256 = emptySha, SenderId = resumeSender, ConfirmedChunks = 1, UpdatedAtMs = resumeNow
    }));
resumeStore.Prune(resumeNow + (long)IncomingResumeRecord.MaxAge.TotalMilliseconds + 1);
Check("expired resume records and partial files are pruned after 7 days",
    resumeStore.FindIncoming("t-resume") is null &&
    resumeStore.FindOutgoing("t-send-resume") is null &&
    !File.Exists(resumePartial));
try { Directory.Delete(resumeRoot, recursive: true); } catch { }

// ------------------------------------------------------ secure session gate
var secureGate = new SecureSessionGate();
Check("application-data gate starts closed", !secureGate.CanExchangeApplicationData);
CheckEqual("gate starts disconnected", SecureSessionGate.SessionState.Disconnected, secureGate.State);
secureGate.OnTransportConnected();
CheckEqual("Bluetooth connection is only a transport state",
    SecureSessionGate.SessionState.TransportConnected, secureGate.State);
Check("Bluetooth connection alone never authorizes application data",
    !secureGate.CanExchangeApplicationData);
secureGate.OnDisconnected();
Check("disconnect keeps the gate closed", !secureGate.CanExchangeApplicationData);

secureGate.OnTransportConnected();
secureGate.OnNoiseHandshakeStarted();
secureGate.OnKnownPeerKeyMatched();
secureGate.OnAuthenticatedAfterNoiseCore();
CheckEqual("Noise mutual authentication reaches the authenticated state",
    SecureSessionGate.SessionState.Authenticated, secureGate.State);
Check("Noise authentication alone does not open the application-data gate",
    !secureGate.CanExchangeApplicationData);
secureGate.OnApplicationFramesReady();
Check("the app-data gate opens only after encrypted frame directions are marked ready",
    secureGate.CanExchangeApplicationData);
secureGate.OnDisconnected();
Check("disconnect closes the app-data gate after frame readiness",
    !secureGate.CanExchangeApplicationData);


void Check(string name, bool condition)
{
    Console.WriteLine($"{(condition ? "PASS" : "FAIL")}  {name}");
    if (!condition)
        failures++;
}

void CheckEqual<T>(string name, T expected, T actual)
{
    var ok = EqualityComparer<T>.Default.Equals(expected, actual);
    Console.WriteLine($"{(ok ? "PASS" : "FAIL")}  {name}");
    if (!ok)
    {
        Console.WriteLine($"      expected: {expected}");
        Console.WriteLine($"      actual:   {actual}");
        failures++;
    }
}

// ------------------------------------------------------- RFCOMM framing
var rfcommMessage = new byte[] { 0x11, 0x22, 0x33 };
var rfcommFrame = RfcommNoiseFraming.Encode(rfcommMessage);
CheckEqual("RFCOMM Noise envelope uses two-byte big-endian length",
    "0003112233", Convert.ToHexString(rfcommFrame));
CheckEqual("RFCOMM Noise envelope decodes the original message length",
    3, RfcommNoiseFraming.DecodeLength(rfcommFrame.AsSpan(0, 2)));
Check("RFCOMM Noise envelope rejects an empty message",
    Throws<InvalidDataException>(() => RfcommNoiseFraming.Encode(Array.Empty<byte>())));
Check("RFCOMM Noise envelope rejects a zero-length prefix",
    Throws<InvalidDataException>(() => RfcommNoiseFraming.DecodeLength(new byte[] { 0, 0 })));
var maximumRfcommMessage = new byte[ RfcommNoiseFraming.MaximumMessageLength ];
var maximumRfcommFrame = RfcommNoiseFraming.Encode(maximumRfcommMessage);
CheckEqual("RFCOMM Noise envelope accepts the maximum uint16 message length",
    RfcommNoiseFraming.MaximumMessageLength,
    RfcommNoiseFraming.DecodeLength(maximumRfcommFrame.AsSpan(0, 2)));
CryptographicOperations.ZeroMemory(maximumRfcommMessage);
CryptographicOperations.ZeroMemory(maximumRfcommFrame);
CryptographicOperations.ZeroMemory(rfcommFrame);

bool Throws<T>(Action action) where T : Exception
{
    try { action(); return false; }
    catch (T) { return true; }
}

// ------------------------------------------------ Windows Rust Noise + DPAPI
var nativeTestRoot = Path.Combine(Path.GetTempPath(), "ecosys-noise-selftest-" + Guid.NewGuid().ToString("N"));
try
{
    var core = new NativeNoise();
    var aliceStore = new NoiseIdentityStore(Path.Combine(nativeTestRoot, "alice"));
    var bobStore = new NoiseIdentityStore(Path.Combine(nativeTestRoot, "bob"));
    using var aliceIdentity = aliceStore.LoadOrCreate(core);
    using var bobIdentity = bobStore.LoadOrCreate(core);
    using var restoredAliceIdentity = new NoiseIdentityStore(Path.Combine(nativeTestRoot, "alice")).LoadOrCreate(core);

    Check("Windows DPAPI Noise identity survives reload",
        aliceIdentity.PublicKey.SequenceEqual(restoredAliceIdentity.PublicKey));

    using var initiator = aliceIdentity.WithPrivateKey(
        privateKey => core.CreateHandshake(NativeNoise.Initiator, privateKey));
    using var responder = bobIdentity.WithPrivateKey(
        privateKey => core.CreateHandshake(NativeNoise.Responder, privateKey));

    var message1 = initiator.Write(Array.Empty<byte>());
    Check("Noise XX message 1 is produced", message1.Length > 0);
    Check("Noise XX responder accepts message 1", responder.Read(message1).Length == 0);

    var message2 = responder.Write(Array.Empty<byte>());
    Check("Noise XX initiator accepts message 2", initiator.Read(message2).Length == 0);

    var message3 = initiator.Write(Array.Empty<byte>());
    Check("Noise XX responder accepts message 3", responder.Read(message3).Length == 0);
    Check("both Windows Noise handshakes reach the finished state",
        initiator.IsFinished && responder.IsFinished);

    using var alicePending = initiator.Finish();
    using var bobPending = responder.Finish();
    Check("both peers derive the same SAS", alicePending.PairingCode == bobPending.PairingCode);

    var aliceConfirmation = alicePending.SendConfirmation(localUserConfirmed: true);
    var bobConfirmation = bobPending.SendConfirmation(localUserConfirmed: true);
    alicePending.ReceiveConfirmation(bobConfirmation);
    bobPending.ReceiveConfirmation(aliceConfirmation);

    using var aliceSession = alicePending.Authorize(aliceStore);
    using var bobSession = bobPending.Authorize(bobStore);
    var nativePlaintext = Encoding.UTF8.GetBytes("native Noise frame round-trip");
    var encryptedFrame = aliceSession.EncryptFrame(nativePlaintext);
    var decryptedFrame = bobSession.DecryptFrame(encryptedFrame);
    Check("Windows Rust sessions encrypt and authenticate a complete frame",
        nativePlaintext.SequenceEqual(decryptedFrame));

    var tamperedFrame = encryptedFrame.ToArray();
    tamperedFrame[^1] ^= 0x01;
    Check("tampered Windows frame is rejected and closes the receive session",
        Throws<InvalidOperationException>(() => bobSession.DecryptFrame(tamperedFrame)));
    Check("closed Windows receive session cannot be reused",
        Throws<ObjectDisposedException>(() => bobSession.DecryptFrame(encryptedFrame)));
    CryptographicOperations.ZeroMemory(tamperedFrame);

    // Windows file transfer: shared Rust encoders, consent-gated receiver and quarantine store.
    var fileData = new byte[FileTransferRules.ChunkBytes + 17];
    for (var index = 0; index < fileData.Length; index++)
        fileData[index] = (byte)(index % 251);
    var fileDigest = Convert.ToHexString(SHA256.HashData(fileData)).ToLowerInvariant();
    var fileOffer = new IncomingFileOffer("t-selftest", "bericht.bin", fileData.Length, 2, fileDigest);
    Check("file receiver rejects an invalid offer", Throws<InvalidDataException>(() =>
        NativeNoise.CreateFileReceiver("t-1", "../bad", 1, 1, emptySha)));

    var fileOfferEnvelope = NativeNoise.EncodeFileOffer(
        aliceIdentity.PublicKey, "fm-1", 1, fileOffer.TransferId, fileOffer.FileName,
        (ulong)fileOffer.Size, fileOffer.Chunks, fileOffer.Sha256);
    using (var document = JsonDocument.Parse(fileOfferEnvelope))
    {
        var root = document.RootElement;
        Check("Rust file.start encoder produces a valid ecosys/1 offer",
            root.GetProperty("protocol").GetString() == "ecosys/1" &&
            root.GetProperty("type").GetString() == "file.start" &&
            root.GetProperty("payload").GetProperty("fileName").GetString() == "bericht.bin" &&
            root.GetProperty("payload").GetProperty("chunks").GetInt64() == 2);
    }
    var fileChunkEnvelope = NativeNoise.EncodeFileChunk(
        aliceIdentity.PublicKey, "fm-2", 2, fileOffer.TransferId, 0, new byte[] { 1, 2, 3 });
    using (var document = JsonDocument.Parse(fileChunkEnvelope))
    {
        var root = document.RootElement;
        var payload = root.GetProperty("payload");
        Check("Rust file.chunk encoder Base64-encodes raw bytes",
            root.GetProperty("type").GetString() == "file.chunk" &&
            payload.GetProperty("data").GetString() == "AQID" &&
            payload.GetProperty("index").GetInt64() == 0);
    }
    using (var document = JsonDocument.Parse(
        NativeNoise.EncodeFileAccept(aliceIdentity.PublicKey, "fm-3", 3, fileOffer.TransferId)))
        Check("Rust file.accept encoder produces a valid envelope",
            document.RootElement.GetProperty("type").GetString() == "file.accept");
    using (var document = JsonDocument.Parse(
        NativeNoise.EncodeFileComplete(aliceIdentity.PublicKey, "fm-4", 4, fileOffer.TransferId, fileDigest)))
        Check("Rust file.complete encoder produces a valid envelope",
            document.RootElement.GetProperty("type").GetString() == "file.complete" &&
            document.RootElement.GetProperty("payload").GetProperty("sha256").GetString() == fileDigest);

    using (var receiver = NativeNoise.CreateFileReceiver(
        fileOffer.TransferId, fileOffer.FileName, (ulong)fileOffer.Size, fileOffer.Chunks, fileOffer.Sha256))
    {
        Check("file receiver refuses chunks before consent",
            Throws<InvalidOperationException>(() => receiver.AcceptChunk(0, fileData.AsSpan(0, FileTransferRules.ChunkBytes))));
        receiver.Accept();
        Check("file receiver rejects an out-of-order chunk",
            Throws<InvalidOperationException>(() => receiver.AcceptChunk(1, fileData.AsSpan(FileTransferRules.ChunkBytes))));
    }

    var quarantineDir = Path.Combine(nativeTestRoot, "quarantine");
    var receivedDir = Path.Combine(nativeTestRoot, "received");
    using (var receiver = new WindowsFileReceiver(fileOffer, quarantineDir, receivedDir))
    {
        receiver.Accept();
        receiver.AppendChunk(0, Convert.ToBase64String(fileData, 0, FileTransferRules.ChunkBytes));
        receiver.AppendChunk(1, Convert.ToBase64String(fileData, FileTransferRules.ChunkBytes, 17));
        var savedPath = receiver.CompleteAndPublish();
        Check("quarantine publishes only the verified file",
            savedPath == Path.Combine(receivedDir, "bericht.bin") &&
            File.ReadAllBytes(savedPath).SequenceEqual(fileData) &&
            (!Directory.Exists(quarantineDir) || Directory.GetFiles(quarantineDir).Length == 0));
    }
    using (var receiver = new WindowsFileReceiver(fileOffer, quarantineDir, receivedDir))
    {
        receiver.Accept();
        Check("invalid Base64 chunk discards the quarantine file",
            Throws<InvalidDataException>(() => receiver.AppendChunk(0, "not base64!")) &&
            (!Directory.Exists(quarantineDir) || Directory.GetFiles(quarantineDir).Length == 0));
    }
    using (var receiver = new WindowsFileReceiver(fileOffer with { Sha256 = new string('a', 64) }, quarantineDir, receivedDir))
    {
        receiver.Accept();
        receiver.AppendChunk(0, Convert.ToBase64String(fileData, 0, FileTransferRules.ChunkBytes));
        receiver.AppendChunk(1, Convert.ToBase64String(fileData, FileTransferRules.ChunkBytes, 17));
        Check("digest mismatch discards the quarantine file",
            Throws<InvalidDataException>(() => receiver.CompleteAndPublish()) &&
            (!Directory.Exists(quarantineDir) || Directory.GetFiles(quarantineDir).Length == 0) &&
            Directory.GetFiles(receivedDir).Length == 1);
    }

    var alicePins = aliceStore.LoadTrustedKeysFlat();
    var bobPins = bobStore.LoadTrustedKeysFlat();
    Check("authorization persists the authenticated remote key in DPAPI",
        alicePins.Length == 32 && alicePins.SequenceEqual(bobIdentity.PublicKey) &&
        bobPins.Length == 32 && bobPins.SequenceEqual(aliceIdentity.PublicKey));
    CryptographicOperations.ZeroMemory(alicePins);
    CryptographicOperations.ZeroMemory(bobPins);

    var identityFile = Path.Combine(nativeTestRoot, "alice", "noise-identity.dpapi");
    File.WriteAllBytes(identityFile, new byte[] { 0x01, 0x02, 0x03 });
    var corruptIdentityRejected = false;
    try
    {
        using var shouldNotRegenerate = new NoiseIdentityStore(Path.Combine(nativeTestRoot, "alice")).LoadOrCreate(core);
    }
    catch (CryptographicException)
    {
        corruptIdentityRejected = true;
    }
    Check("corrupt DPAPI identity is rejected instead of silently regenerated", corruptIdentityRejected);
}
catch (Exception error)
{
    Check($"Windows Rust Noise/.NET/DPAPI integration self-test ({error.GetType().Name}: {error.Message})", false);
}
finally
{
    try { if (Directory.Exists(nativeTestRoot)) Directory.Delete(nativeTestRoot, recursive: true); }
    catch { /* Best effort cleanup of test-only DPAPI records. */ }
}

// ---------------------------------------------------------------- hashing
// The same value the Android unit test asserts, so both clients agree.
CheckEqual("hash of \"hallo\" matches the shared vector", "sha256:d3751d33f9cd5049", ClipboardSync.HashOf("hallo"));
CheckEqual("byte length counts UTF-8, not characters", 5, ClipboardSync.Create("grün")!.Bytes);

// ------------------------------------------------------------- validation
Check("null text is rejected", ClipboardSync.Create(null) is null);
Check("empty text is rejected", ClipboardSync.Create("") is null);
Check("text over the limit is rejected", ClipboardSync.Create(new string('a', ClipboardSync.MaxChars + 1)) is null);
Check("text at the limit is accepted", ClipboardSync.Create(new string('a', ClipboardSync.MaxChars)) is not null);
var emojiAtLimit = ClipboardSync.Create(string.Concat(Enumerable.Repeat("😀", ClipboardSync.MaxChars)));
Check("the limit counts Unicode code points, not UTF-16 units", emojiAtLimit is not null && emojiAtLimit.Bytes == ClipboardSync.MaxChars * 4);
Check("code points over the limit are rejected", ClipboardSync.Create(string.Concat(Enumerable.Repeat("😀", ClipboardSync.MaxChars + 1))) is null);

var hallo = ClipboardSync.Create("hallo")!;
Check("valid payload is accepted", ClipboardSync.Accept("hallo", hallo.Hash, hallo.Bytes) == hallo);
Check("mismatching hash is rejected", ClipboardSync.Accept("hallo", "sha256:0000000000000000", hallo.Bytes) is null);
Check("mismatching byte count is rejected", ClipboardSync.Accept("hallo", hallo.Hash, 99) is null);
Check("missing hash is rejected", ClipboardSync.Accept("hallo", null, hallo.Bytes) is null);
Check("missing byte count is tolerated", ClipboardSync.Accept("hallo", hallo.Hash) == hallo);

// ---------------------------------------------------------------- gating
var sync = new ClipboardSync();
Check("sharing is off by default", !sync.Enabled);
Check("disabled sharing sends nothing", sync.Outgoing("hallo") is null);
Check("disabled sharing accepts nothing", sync.Incoming("hallo", hallo.Hash) is null);

Check("enabling reports a change", sync.SetEnabled(true));
Check("enabling twice reports no change", !sync.SetEnabled(true));

CheckEqual("first distinct value is sent", "hallo", sync.Outgoing("hallo")?.Text);
Check("unchanged value is not sent again", sync.Outgoing("hallo") is null);
Check("empty value is not sent", sync.Outgoing("") is null);
CheckEqual("a new value is sent", "welt", sync.Outgoing("welt")?.Text);

// -------------------------------------------------------- echo prevention
var peer = ClipboardSync.Create("von android")!;
var applied = sync.Incoming(peer.Text, peer.Hash, peer.Bytes);
CheckEqual("incoming value is applied", "von android", applied?.Text);
Check("applied value is not echoed back to the peer", sync.Outgoing("von android") is null);
CheckEqual("local value still goes out afterwards", "lokal", sync.Outgoing("lokal")?.Text);
Check("invalid incoming hash is dropped", sync.Incoming("fremd", "sha256:1111111111111111") is null);

// --------------------------------------------------------------- toggling
sync.SetEnabled(false);
Check("disabling stops sending", sync.Outgoing("hallo") is null);
Check("disabling stops receiving", sync.Incoming(peer.Text, peer.Hash, peer.Bytes) is null);
sync.SetEnabled(true);
CheckEqual("re-enabling forgets the send cache", "hallo", sync.Outgoing("hallo")?.Text);
sync.AllowResend();
CheckEqual("explicit resend pushes the same value again", "hallo", sync.Outgoing("hallo")?.Text);

// ------------------------------------------------- clipboard peer consent
var peerIdA = "noise-" + new string('a', 64);
var peerIdB = "noise-" + new string('b', 64);
var clipStore = new ClipboardPeerStore();
Check("clipboard allowlist starts empty", !clipStore.IsAllowed(peerIdA));
Check("legacy display ids are rejected for clipboard consent", !clipStore.SetAllowed("android-1", true) && !clipStore.IsAllowed("android-1"));
Check("malformed noise ids are rejected", !clipStore.SetAllowed("noise-ABC", true));
Check("a key-bound authenticated peer can be allowlisted", clipStore.SetAllowed(peerIdA, true));
Check("allowlisting twice reports no change", !clipStore.SetAllowed(peerIdA, true));
Check("another peer stays disallowed", !clipStore.IsAllowed(peerIdB));
Check("forgetting a peer reports a change", clipStore.SetAllowed(peerIdA, false));
Check("forgetting a peer twice reports no change", !clipStore.SetAllowed(peerIdA, false));
Check("forgetting keeps other peers disallowed", !clipStore.IsAllowed(peerIdB));
clipStore.SetAllowed(peerIdA, true);

Check("damaged clipboard allowlist decodes to empty", ClipboardPeerStore.Decode("{nope").Count == 0);
Check("wrong clipboard allowlist version decodes to empty", ClipboardPeerStore.Decode("{\"version\":2,\"peers\":[]}").Count == 0);
Check("invalid clipboard allowlist entry fails closed", ClipboardPeerStore.Decode("{\"version\":1,\"peers\":[\"android-1\"]}").Count == 0);

var clipboardStoreRoot = Path.Combine(Path.GetTempPath(), "ecosys-clipboard-selftest-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(clipboardStoreRoot);
var clipboardStorePath = Path.Combine(clipboardStoreRoot, "clipboard-peers.json");
var persistedClipboardStore = ClipboardPeerStore.Open(clipboardStorePath);
Check("clipboard allowlist creates its file", persistedClipboardStore.SetAllowed(peerIdA, true) && File.Exists(clipboardStorePath));
var reloadedClipboardStore = ClipboardPeerStore.Open(clipboardStorePath);
Check("clipboard allowlist survives a restart", reloadedClipboardStore.IsAllowed(peerIdA) && !reloadedClipboardStore.IsAllowed(peerIdB));
Check("clipboard allowlist stores only peer ids", reloadedClipboardStore.Peers.Count == 1 && reloadedClipboardStore.Peers.First() == peerIdA);
var corruptClipboardPath = Path.Combine(clipboardStoreRoot, "corrupt.json");
File.WriteAllText(corruptClipboardPath, "{nope");
var corruptClipboardStore = ClipboardPeerStore.Open(corruptClipboardPath);
Check("corrupt clipboard allowlist fails closed to empty", corruptClipboardStore.Peers.Count == 0 && !corruptClipboardStore.IsAllowed(peerIdA));
try { Directory.Delete(clipboardStoreRoot, recursive: true); } catch { /* Best effort cleanup of test-only files. */ }

// ------------------------------------------------- clipboard coordinator
var coordStore = new ClipboardPeerStore();
coordStore.SetAllowed(peerIdA, true);
var coordinator = new ClipboardCoordinator(coordStore);
Check("clipboard coordinator is idle before authentication", !coordinator.SessionReady && coordinator.PrepareAutoSend("hallo").Block == ClipboardSendBlock.NoSession);
Check("clipboard consent cannot be toggled without a session", !coordinator.CanToggle && !coordinator.Toggle(out _));

coordinator.SetSession(true);
Check("peer is unknown until a validated frame arrives", !coordinator.CanToggle && !coordinator.PeerAllowed && coordinator.PrepareManualSend("hallo").Block == ClipboardSendBlock.NoSession);
Check("attaching the allowlisted peer enables sharing", coordinator.AttachPeer(peerIdA) && coordinator.PeerAllowed && coordinator.SharingEnabled);
Check("invalid peer ids are ignored", !coordinator.AttachPeer("android-1") && coordinator.PeerDeviceId == peerIdA);
Check("remote clipboard starts disabled", !coordinator.RemoteEnabled && coordinator.PrepareAutoSend("hallo").Block == ClipboardSendBlock.RemoteDisabled);
Check("manual send also waits for remote consent", coordinator.PrepareManualSend("hallo").Block == ClipboardSendBlock.RemoteDisabled);

Check("remote consent is tracked", coordinator.HandleRemoteState(true, ClipboardSync.MaxChars) && coordinator.RemoteEnabled);
var autoFirst = coordinator.PrepareAutoSend("hallo");
Check("first clipboard value passes all gates", autoFirst.CanSend && autoFirst.Update?.Text == "hallo");
Check("unchanged value is not auto-sent twice", coordinator.PrepareAutoSend("hallo").Block == ClipboardSendBlock.NotSendable);
var manualRepeat = coordinator.PrepareManualSend("hallo");
Check("explicit send resends the same local value", manualRepeat.CanSend && manualRepeat.Update?.Text == "hallo");

var fromPeer = ClipboardSync.Create("von ios")!;
Check("non-text clipboard formats are ignored", !coordinator.HandleIncomingSet("image/png", fromPeer.Text, fromPeer.Hash, fromPeer.Bytes, out var ignoredFormat) && ignoredFormat is null);
Check("valid clipboard.set from the allowed peer is applied", coordinator.HandleIncomingSet(ClipboardSync.Format, fromPeer.Text, fromPeer.Hash, fromPeer.Bytes, out var appliedFromPeer) && appliedFromPeer == fromPeer);
Check("applied remote value is not auto-sent back", coordinator.PrepareAutoSend("von ios").Block == ClipboardSendBlock.NotSendable);
var manualRemote = coordinator.PrepareManualSend("von ios");
Check("explicit send can resend a value just received from the peer", manualRemote.CanSend && manualRemote.Update == fromPeer);
coordinator.OnSendFailed();
Check("a failed manual resend keeps echo suppression for the remote value", coordinator.PrepareAutoSend("von ios").Block == ClipboardSendBlock.NotSendable);
Check("the user can explicitly retry the remote value after a failure", coordinator.PrepareManualSend("von ios").CanSend);
Check("tampered incoming hash is ignored", !coordinator.HandleIncomingSet(ClipboardSync.Format, "fremd", "sha256:0000000000000000", 5, out _));
Check("a new local value still auto-sends", coordinator.PrepareAutoSend("lokal").CanSend);

Check("remote limit blocks oversized automatic values", coordinator.HandleRemoteState(true, 4) && coordinator.PrepareAutoSend("12345").Block == ClipboardSendBlock.TooLarge);
Check("empty manual send is rejected", coordinator.PrepareManualSend("").Block == ClipboardSendBlock.Empty);
coordinator.HandleRemoteState(true, ClipboardSync.MaxChars);

Check("toggle off changes consent and requests a state message", coordinator.Toggle(out var offState) && offState is { Enabled: false } && !coordinator.PeerAllowed && !coordinator.SharingEnabled);
Check("disabled peer cannot auto-send", coordinator.PrepareAutoSend("neu").Block == ClipboardSendBlock.PeerNotAllowed);
Check("disabled peer cannot apply clipboard.set", !coordinator.HandleIncomingSet(ClipboardSync.Format, fromPeer.Text, fromPeer.Hash, fromPeer.Bytes, out _));
Check("toggle on restores consent and requests a state message", coordinator.Toggle(out var onState) && onState is { Enabled: true } && coordinator.PeerAllowed && coordinator.SharingEnabled);
Check("re-enabled sharing forgets the previous send cache", coordinator.PrepareAutoSend("hallo").CanSend);

coordinator.SetSession(false);
Check("session end clears clipboard state but keeps the allowlist", !coordinator.SessionReady && !coordinator.PeerAllowed && !coordinator.RemoteEnabled && coordinator.PeerDeviceId is null && coordStore.IsAllowed(peerIdA));
coordinator.SetSession(true);
coordinator.AttachPeer(peerIdA);
Check("reconnected allowlisted peer needs a fresh remote state", coordinator.PeerAllowed && !coordinator.RemoteEnabled && coordinator.PrepareAutoSend("hallo").Block == ClipboardSendBlock.RemoteDisabled);

var otherCoordinator = new ClipboardCoordinator(coordStore);
otherCoordinator.SetSession(true);
otherCoordinator.AttachPeer(peerIdB);
Check("a non-allowlisted peer is not shared with", !otherCoordinator.PeerAllowed && otherCoordinator.PrepareAutoSend("hallo").Block == ClipboardSendBlock.PeerNotAllowed);
otherCoordinator.HandleRemoteState(true, ClipboardSync.MaxChars);
Check("non-allowlisted peer cannot apply clipboard.set", !otherCoordinator.HandleIncomingSet(ClipboardSync.Format, fromPeer.Text, fromPeer.Hash, fromPeer.Bytes, out _));

// ------------------------------------------------------------- envelopes
var message = EcosysMessage.ClipboardSet("windows-abc", hallo);
var json = message.ToJsonString();

using (var document = JsonDocument.Parse(json))
{
    var root = document.RootElement;
    CheckEqual("envelope protocol", "ecosys/1", root.GetProperty("protocol").GetString());
    CheckEqual("envelope type", "clipboard.set", root.GetProperty("type").GetString());
    CheckEqual("envelope sender", "windows-abc", root.GetProperty("sender").GetString());
    Check("envelope carries a message id", root.GetProperty("messageId").GetString() is { Length: > 0 });
    Check("envelope carries a timestamp", root.GetProperty("timestamp").GetInt64() > 0);
    var payload = root.GetProperty("payload");
    CheckEqual("payload format", "text/plain", payload.GetProperty("format").GetString());
    CheckEqual("payload bytes", hallo.Bytes, payload.GetProperty("bytes").GetInt32());
}

Check("clipboard.set round-trips through the parser", EcosysMessage.TryParseClipboard(json, out var parsedText, out var parsedHash, out var parsedBytes));
CheckEqual("round-tripped text", "hallo", parsedText);
CheckEqual("round-tripped hash", hallo.Hash, parsedHash);
CheckEqual("round-tripped byte count", hallo.Bytes, parsedBytes);
Check("clipboard.set is not accepted as clipboard.state", !EcosysMessage.TryParseClipboardState(json, out _, out _));
Check("malformed JSON is rejected", !EcosysMessage.TryParseClipboard("{nope", out _, out _, out _));
Check("foreign protocol JSON is rejected", !EcosysMessage.TryParseClipboard("{\"protocol\":\"other/1\",\"type\":\"clipboard.set\"}", out _, out _, out _));

var stateJson = EcosysMessage.ClipboardState("windows-abc", true).ToJsonString();
Check("clipboard.state round-trips", EcosysMessage.TryParseClipboardState(stateJson, out var stateEnabled, out var stateMax));
Check("clipboard.state enabled flag", stateEnabled);
CheckEqual("clipboard.state advertises the limit", ClipboardSync.MaxChars, stateMax);
Check("clipboard.state is not accepted as clipboard.set", !EcosysMessage.TryParseClipboard(stateJson, out _, out _, out _));

// ------------------------------------------------------------ known peers
var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
var peers = new KnownPeers();

Check("history starts empty", peers.List.Count == 0);
Check("unknown device is not trusted", !peers.IsTrusted("android-1"));
Check("confirming an unknown device is refused", !peers.SetTrusted("android-1", true));

Check("a first sighting is stored", peers.Record("android-1", "Pixel", "android", now - 5_000));
CheckEqual("history holds one device", 1, peers.List.Count);
CheckEqual("the reported name is kept", "Pixel", peers.Find("android-1")?.Name);
CheckEqual("the platform is kept", "android", peers.Find("android-1")?.Platform);
Check("new devices start unconfirmed", !peers.IsTrusted("android-1"));
Check("blank ids are ignored", !peers.Record(" ", "Namenlos", "android", now));
Check("missing ids are ignored", !peers.Record(null, "Namenlos", "android", now));

Check("confirming reports a change", peers.SetTrusted("android-1", true));
Check("confirming twice reports no change", !peers.SetTrusted("android-1", true));
Check("a confirmed device is trusted", peers.IsTrusted("android-1"));

Check("a later sighting updates the entry", peers.Record("android-1", "Pixel 8", "android", now));
CheckEqual("the newer name wins", "Pixel 8", peers.Find("android-1")?.Name);
Check("confirmation survives a later sighting", peers.IsTrusted("android-1"));
Check("the same sighting twice reports no change", !peers.Record("android-1", "Pixel 8", "android", now));

peers.Record("windows-1", "Büro-PC", "windows", now - 1_000);
CheckEqual("the newest device is listed first", "android-1", peers.List[0].Id);

for (var index = 0; index < KnownPeers.MaxPeers + 5; index++)
    peers.Record($"android-extra-{index}", $"Gerät {index}", "android", now - 100_000 + index);

CheckEqual("history is capped", KnownPeers.MaxPeers, peers.List.Count);
Check("a confirmed device is never pruned", peers.IsTrusted("android-1"));
Check("the oldest unconfirmed devices are dropped", peers.Find("android-extra-0") is null);
Check("a newer unconfirmed device is kept", peers.Find("windows-1") is not null);

var dropped = peers.ForgetUntrusted();
CheckEqual("clearing removes only unconfirmed devices", KnownPeers.MaxPeers - 1, dropped);
CheckEqual("one device remains after clearing", 1, peers.List.Count);
Check("the remaining device is the confirmed one", peers.IsTrusted("android-1"));

var encoded = KnownPeers.Encode(peers.List);
var restored = KnownPeers.Decode(encoded);
CheckEqual("stored history round-trips", 1, restored.Count);
CheckEqual("round-trip keeps the id", "android-1", restored[0].Id);
CheckEqual("round-trip keeps the name", "Pixel 8", restored[0].Name);
Check("round-trip keeps the confirmation", restored[0].Trusted);

Check("damaged history is ignored", KnownPeers.Decode("{nope").Count == 0);
Check("missing history is ignored", KnownPeers.Decode(null).Count == 0);
Check("a non-array history is ignored", KnownPeers.Decode("{\"peers\":3}").Count == 0);
Check("entries without an id are skipped", KnownPeers.Decode("{\"peers\":[{\"name\":\"ohne id\"}]}").Count == 0);

var duplicates = KnownPeers.Decode(
    "{\"peers\":[{\"id\":\"a\",\"lastSeen\":5,\"trusted\":false},{\"id\":\"a\",\"lastSeen\":9,\"trusted\":true}]}");
CheckEqual("duplicate ids collapse", 1, duplicates.Count);
Check("the newest duplicate wins", duplicates[0].LastSeen == 9 && duplicates[0].Trusted);
CheckEqual("nameless devices get a fallback name", "Unbekanntes Gerät",
    KnownPeers.Decode("{\"peers\":[{\"id\":\"b\"}]}")[0].Name);
CheckEqual("devices without a timestamp start at zero", 0L,
    KnownPeers.Decode("{\"peers\":[{\"id\":\"c\"}]}")[0].LastSeen);

CheckEqual("fresh sightings read as just now", "gerade eben", KnownPeers.DescribeLastSeen(now, now - 30_000));
CheckEqual("future timestamps read as just now", "gerade eben", KnownPeers.DescribeLastSeen(now, now + 5_000));
CheckEqual("minutes are counted", "vor 5 Min", KnownPeers.DescribeLastSeen(now, now - 5 * 60_000));
CheckEqual("hours are counted", "vor 3 Std", KnownPeers.DescribeLastSeen(now, now - 3 * 3_600_000));
CheckEqual("yesterday is named", "gestern", KnownPeers.DescribeLastSeen(now, now - 30 * 3_600_000));
CheckEqual("days are counted", "vor 3 Tagen", KnownPeers.DescribeLastSeen(now, now - 3 * 86_400_000));
Check("older sightings fall back to a date",
    System.Text.RegularExpressions.Regex.IsMatch(
        KnownPeers.DescribeLastSeen(now, now - 40L * 86_400_000), @"^\d{2}\.\d{2}\.\d{4}$"));

// ---------------------------------------------------------------------- NFC
const string nfcPairVector = "ecosys-nfc/1|pair|0011223344556677|12345678|000102030405060708090a0b0c0d0e0f|86292302cb6b1f37ae6515cbcefe96db";
const string nfcSendVector = "ecosys-nfc/1|send|8899aabbccddeeff|00000000|f0e0d0c0b0a090807060504030201000|bf12cb0e347d408f0658dfe5d9ffcb7c";
CheckEqual("NFC token vector length is fixed", 109, nfcPairVector.Length);
CheckEqual("NFC send token vector length is fixed", 109, nfcSendVector.Length);
Check("NFC pair test vector parses and validates",
    NfcToken.TryParse(nfcPairVector, out var parsedPair, out var pairError) &&
    parsedPair is not null && pairError is null &&
    parsedPair.Kind == NfcTokenKind.Pair &&
    parsedPair.Fingerprint == "0011223344556677" &&
    parsedPair.Sas == "12345678" &&
    parsedPair.NonceHex == "000102030405060708090a0b0c0d0e0f" &&
    parsedPair.MacHex == "86292302cb6b1f37ae6515cbcefe96db");
Check("NFC send test vector parses and validates",
    NfcToken.TryParse(nfcSendVector, out var parsedSend, out var sendError) &&
    parsedSend is not null && sendError is null &&
    parsedSend.Kind == NfcTokenKind.Send &&
    parsedSend.Fingerprint == "8899aabbccddeeff" &&
    parsedSend.Sas == "00000000" &&
    parsedSend.NonceHex == "f0e0d0c0b0a090807060504030201000" &&
    parsedSend.MacHex == "bf12cb0e347d408f0658dfe5d9ffcb7c");
CheckEqual("NFC pair token creation reproduces the test vector",
    nfcPairVector,
    NfcToken.Create(NfcTokenKind.Pair, "0011223344556677", "12345678", "000102030405060708090a0b0c0d0e0f"));
CheckEqual("NFC send token creation reproduces the test vector",
    nfcSendVector,
    NfcToken.Create(NfcTokenKind.Send, "8899aabbccddeeff", "00000000", "f0e0d0c0b0a090807060504030201000"));
CheckEqual("NFC token round-trips through Raw", nfcPairVector, parsedPair?.Raw);

var nfcTamperedSas = nfcPairVector.Replace("|12345678|", "|12345679|");
var nfcTamperedFp = nfcPairVector.Replace("0011223344556677", "0011223344556678");
var nfcTamperedNonce = nfcPairVector.Replace("000102030405060708090a0b0c0d0e0f", "000102030405060708090a0b0c0d0e0e");
var nfcTamperedMac = nfcPairVector[..^1] + "c";
var nfcUppercaseMac = nfcPairVector[..^32] + nfcPairVector[^32..].ToUpperInvariant();
var nfcUppercaseFp = nfcPairVector.Replace("0011223344556677", "00112233445566AA");
var nfcUppercaseNonce = nfcPairVector.Replace("000102030405060708090a0b0c0d0e0f", "000102030405060708090A0B0C0D0E0F");
var nfcWrongVersion = nfcPairVector.Replace("ecosys-nfc/1", "ecosys-nfc/2");
var nfcWrongKind = nfcPairVector.Replace("|pair|", "|bort|");
var nfcExtraField = nfcPairVector + "|x";
var nfcShort = nfcPairVector[..^1];
var nfcNonDigitsSas = nfcPairVector.Replace("|12345678|", "|1234567a|");
var nfcSpacedSas = nfcPairVector.Replace("|12345678|", "|1234 5678|");
var nfcSendWithSas = nfcSendVector.Replace("|00000000|", "|12345678|");
Check("NFC token rejects a tampered SAS", !NfcToken.TryParse(nfcTamperedSas, out _, out _));
Check("NFC token rejects a tampered fingerprint", !NfcToken.TryParse(nfcTamperedFp, out _, out _));
Check("NFC token rejects a tampered nonce", !NfcToken.TryParse(nfcTamperedNonce, out _, out _));
Check("NFC token rejects a tampered MAC", !NfcToken.TryParse(nfcTamperedMac, out _, out _));
Check("NFC token rejects uppercase hex",
    !NfcToken.TryParse(nfcUppercaseMac, out _, out _) &&
    !NfcToken.TryParse(nfcUppercaseFp, out _, out _) &&
    !NfcToken.TryParse(nfcUppercaseNonce, out _, out _));
Check("NFC token rejects wrong version, kind, non-digits, spaces and extra fields",
    !NfcToken.TryParse(nfcWrongVersion, out _, out _) &&
    !NfcToken.TryParse(nfcWrongKind, out _, out _) &&
    !NfcToken.TryParse(nfcNonDigitsSas, out _, out _) &&
    !NfcToken.TryParse(nfcSpacedSas, out _, out _) &&
    !NfcToken.TryParse(nfcExtraField, out _, out _) &&
    !NfcToken.TryParse(nfcShort, out _, out _) &&
    !NfcToken.TryParse(null, out _, out _) &&
    !NfcToken.TryParse("", out _, out _));
Check("NFC send token rejects a non-zero SAS", !NfcToken.TryParse(nfcSendWithSas, out _, out _));
Check("NFC token creation rejects invalid field values",
    Throws<ArgumentException>(() => NfcToken.Create(NfcTokenKind.Pair, "XYZ", "12345678", new string('0', 32))) &&
    Throws<ArgumentException>(() => NfcToken.Create(NfcTokenKind.Pair, "0011223344556677", "1234", new string('0', 32))) &&
    Throws<ArgumentException>(() => NfcToken.Create(NfcTokenKind.Send, "0011223344556677", "12345678", new string('0', 32))));
CheckEqual("NFC SAS normalization removes the display space", "12345678", NfcToken.NormalizedSas("1234 5678"));
CheckEqual("NFC SAS normalization accepts compact digits", "12345678", NfcToken.NormalizedSas(" 12345678 "));
Check("NFC SAS normalization rejects invalid input",
    NfcToken.NormalizedSas(null) is null &&
    NfcToken.NormalizedSas("") is null &&
    NfcToken.NormalizedSas("1234 567") is null &&
    NfcToken.NormalizedSas("1234 56789") is null &&
    NfcToken.NormalizedSas("1234-5678") is null &&
    NfcToken.NormalizedSas("1234 567a") is null);
CheckEqual("NFC SAS formatting restores the display space", "1234 5678", NfcToken.FormatSas("12345678"));
Check("NFC fingerprint uses the first 8 bytes of the Noise key",
    NfcToken.FingerprintOf(Enumerable.Range(0, 32).Select(i => (byte)i).ToArray()) == "0001020304050607" &&
    NfcToken.FingerprintOf(new byte[31]) is null &&
    NfcToken.FingerprintOf(null) is null);
var nfcRandomToken = NfcToken.CreatePairToken("0011223344556677", "1234 5678");
Check("NFC randomly created token parses and keeps the normalized SAS",
    NfcToken.TryParse(nfcRandomToken, out var randomParsed, out _) && randomParsed?.Sas == "12345678");
Check("two NFC tokens use different nonces",
    NfcToken.CreateSendToken("0011223344556677") != NfcToken.CreateSendToken("0011223344556677"));

var nfcClock = new DateTimeOffset(2026, 12, 30, 12, 0, 0, TimeSpan.Zero);
var nfcReplay = new NfcReplayCache(clock: () => nfcClock);
Check("NFC replay cache accepts a fresh nonce", nfcReplay.TryAccept("nonce-a"));
Check("NFC replay cache rejects a duplicate nonce", !nfcReplay.TryAccept("nonce-a"));
Check("NFC replay cache accepts another nonce", nfcReplay.TryAccept("nonce-b"));
Check("NFC replay cache rejects blank nonces", !nfcReplay.TryAccept(null) && !nfcReplay.TryAccept(""));
Check("NFC replay cache expires entries after five minutes", nfcReplay.TryAccept("nonce-a", nfcClock.AddMinutes(5).AddSeconds(1)));
var nfcBoundedReplay = new NfcReplayCache(capacity: 2);
Check("NFC replay cache accepts up to capacity",
    nfcBoundedReplay.TryAccept("one", nfcClock) && nfcBoundedReplay.TryAccept("two", nfcClock.AddSeconds(1)));
Check("NFC replay cache drops the oldest entry at capacity",
    nfcBoundedReplay.TryAccept("three", nfcClock.AddSeconds(2)) &&
    nfcBoundedReplay.TryAccept("one", nfcClock.AddSeconds(3)) &&
    !nfcBoundedReplay.TryAccept("three", nfcClock.AddSeconds(4)) &&
    nfcBoundedReplay.TryAccept("two", nfcClock.AddSeconds(4)));

CheckEqual("NFC SELECT APDU targets the Ecosys HCE AID",
    "00A404000AF045434F5359534E4643", Convert.ToHexString(NfcToken.BuildSelectApdu()));
var nfcExchangeApdu = NfcToken.BuildExchangeApdu(nfcPairVector);
Check("NFC EXCHANGE APDU carries the UTF-8 token after the 5-byte header",
    nfcExchangeApdu.Length == 5 + nfcPairVector.Length &&
    nfcExchangeApdu[0] == 0x80 && nfcExchangeApdu[1] == 0x10 &&
    nfcExchangeApdu[2] == 0x00 && nfcExchangeApdu[3] == 0x00 &&
    nfcExchangeApdu[4] == (byte)nfcPairVector.Length &&
    Encoding.UTF8.GetString(nfcExchangeApdu, 5, nfcExchangeApdu.Length - 5) == nfcPairVector);
Check("NFC APDU response parsing separates data and status word",
    NfcToken.TryParseResponse(new byte[] { 0x41, 0x42, 0x90, 0x00 }, out var apduData, out var apduSw) &&
    apduData.SequenceEqual(new byte[] { 0x41, 0x42 }) && apduSw == NfcToken.SwOk &&
    NfcToken.TryParseResponse(new byte[] { 0x69, 0x85 }, out var emptyData, out var rejectedSw) &&
    emptyData.Length == 0 && rejectedSw == NfcToken.SwConditionsNotSatisfied &&
    !NfcToken.TryParseResponse(new byte[] { 0x90 }, out _, out _) &&
    !NfcToken.TryParseResponse(null, out _, out _));


// ---------------------------------------------------- continuity camera rules
Check("continuity request payload encodes active flag",
    ContinuityCameraProtocol.BuildVideoRequestPayload(true) == "{\"active\":true}" &&
    ContinuityCameraProtocol.BuildVideoRequestPayload(false) == "{\"active\":false}");
using (var videoStartDoc = JsonDocument.Parse(
    "{\"streamId\":\"v-1\",\"codec\":\"h264\",\"width\":1280,\"height\":720,\"fps\":15}"))
{
    Check("continuity video.start metadata is accepted",
        ContinuityCameraProtocol.TryParseVideoStart(videoStartDoc.RootElement, out var parsedStart) &&
        parsedStart is not null && parsedStart.Width == 1280 && parsedStart.Height == 720 && parsedStart.Fps == 15);
    using var badStartDoc = JsonDocument.Parse(
        "{\"streamId\":\"bad id\",\"codec\":\"h264\",\"width\":1280,\"height\":720,\"fps\":15}");
    Check("continuity video.start rejects invalid identifiers",
        !ContinuityCameraProtocol.TryParseVideoStart(badStartDoc.RootElement, out _));
}
var videoChunkBytes = new byte[] { 0, 0, 0, 1, 0x65, 0x88 };
var videoChunkB64 = Convert.ToBase64String(videoChunkBytes);
Check("continuity video chunk Base64 is canonical and bounded",
    ContinuityCameraProtocol.TryDecodeVideoChunk(videoChunkB64, out var decodedChunk) &&
    decodedChunk is not null && decodedChunk.SequenceEqual(videoChunkBytes) &&
    !ContinuityCameraProtocol.TryDecodeVideoChunk("not base64!", out _) &&
    !ContinuityCameraProtocol.TryDecodeVideoChunk("A===", out _) &&
    !ContinuityCameraProtocol.TryDecodeVideoChunk("", out _) &&
    !ContinuityCameraProtocol.TryDecodeVideoChunk(
        Convert.ToBase64String(new byte[ContinuityCameraProtocol.MaximumChunkBytes + 1]), out _));
var videoReassembler = new VideoFrameChunkReassembler();
var firstHalf = new VideoFrameChunk("v-1", 1, 0, 2, true, 66, new byte[] { 1, 2, 3 });
var secondHalf = new VideoFrameChunk("v-1", 1, 1, 2, true, 66, new byte[] { 4, 5 });
Check("continuity chunk reassembler waits for all chunks",
    !videoReassembler.TryAdd(firstHalf, out _, out _, out _) &&
    videoReassembler.PendingChunkCount == 1);
Check("continuity chunk reassembler rebuilds one access unit in order",
    videoReassembler.TryAdd(secondHalf, out var accessUnit, out var isKeyframe, out var accessTimestamp) &&
    accessUnit is not null && accessUnit.SequenceEqual(new byte[] { 1, 2, 3, 4, 5 }) &&
    isKeyframe && accessTimestamp == 66);
Check("continuity chunk reassembler rejects a frame that starts mid-stream",
    !videoReassembler.TryAdd(secondHalf with { FrameId = 2, ChunkIndex = 1 }, out _, out _, out _));
var nv12Sample = new byte[4 * 2 * 3 / 2];
Array.Fill(nv12Sample, (byte)16);
Array.Fill(nv12Sample, (byte)128, 8, 4);
var bgraSample = new byte[4 * 2 * 4];
Check("NV12 preview conversion fills BGRA pixels for black",
    H264FrameDecoder.Nv12ToBgra(nv12Sample, 4, 2, bgraSample) &&
    bgraSample[3] == 255 && bgraSample[0] <= 2 && bgraSample[1] <= 2 && bgraSample[2] <= 2 &&
    !H264FrameDecoder.Nv12ToBgra(nv12Sample, 4, 2, new byte[3]));

Console.WriteLine();
Console.WriteLine(failures == 0 ? "All checks passed." : $"{failures} check(s) failed.");
return failures == 0 ? 0 : 1;

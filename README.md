# Mic Man (v1.5.0)

Apple Silicon Mac’ler için tamamen yerel, çevrimdışı çalışan macOS ses deşifre, toplantı kaydı, yerleşik kayıt kütüphanesi ve canlı ses-metin takip uygulaması.

## Özellikler

- **Yerleşik Kayıt Kütüphanesi & Sağ Panel:** Uygulama aldığınız her canlı kaydı ve içeri aktardığınız her ses dosyasını metniyle birlikte `~/Library/Application Support/MicMan/Kutuphane/` içinde otomatik saklar. Sağdaki panelde her kayıt kartı üstte başlığını, altında gerçek ses dalga formunu, sağ altta süresini gösterir; tek tıkla ses ve metin anında açılır.
- **Tamamen Çevrimdışı ve Yerel:** İnternet bağlantısı, API anahtarı veya hesap gerektirmez. `whisper.cpp` statik olarak `WHISPER_CURL=OFF` ile derlenir; kayıtlar Mac’inizden dışarı çıkmaz.
- **FaceTime & Toplantı Kaydı (CoreAudio Process Tap):** macOS 14.2+ üzerinde **CoreAudio Process Tap** ile FaceTime dahil tüm sistem sesini yakalar. **Toplantı (Mikrofon + Sistem)** modunda sizin sesiniz (`Ben`) ve karşı tarafın sesi (`Karşı Taraf`) ayrı kanallardan kaydedilip zaman sırasıyla konuşmacı etiketleriyle ayrılır.
- **Tıkla & Dinle, Akıllı Takip ve Arama (`⌘F`):** Kelimeye veya `[dk:sn]` başlığına tıklayınca ses doğrudan o ana atlar ve oynatılır. Elle kaydırınca otomatik takip durur (**Takibe dön** ile geri dönersiniz).
- **Gerçek Ses Dalga Formu (Waveform):** `AVAssetReader` ile çıkarılan ses genliği çubukları çalınan kısmı turuncu, kalan kısmı koyu lacivert gösterir.

## Kısayollar

- `←` / `→` — 5 saniye geri / ileri (dinleme modunda)
- `Space` — Oynat / Duraklat (dinleme modunda)
- `⌘R` — Canlı kaydı başlat / durdur
- `⌘O` — Ses dosyası seç
- `⌘↩` — Deşifre et
- `⌘F` — Metin içinde ara
- `⌘⇧C` — Tüm metni kopyala
- `⌘S` — UTF-8 TXT olarak kaydet

## Kurulum & Derleme

Büyük boyutlu model dosyası (~190 MB) Git deposuna dahil değildir. Sıfırdan klonladıktan sonra `ggml-small-q5_1.bin` modelini `Model/ggml-small-q5_1.bin` konumuna yerleştirip (SHA-256: `ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb`) derleyin:

```zsh
chmod +x build.sh
./build.sh          # Artımlı derleme (Mic Man.app)
./build.sh --clean  # whisper.cpp dahil sıfırdan temiz derleme
```

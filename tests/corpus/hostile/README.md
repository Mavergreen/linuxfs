# Probe replay corpus

The E4 probe slice replays these existing image fixtures under AddressSanitizer
and UndefinedBehaviorSanitizer. The NTFS image is an in-use volume; the APFS
image is encrypted. These are baseline replay cases, not past crashers. Any
new significant failure is retained with its trace and output for review before
it is added here. The full E4 corpus and native mount phase remain open.

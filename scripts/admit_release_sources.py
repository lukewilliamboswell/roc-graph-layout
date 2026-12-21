#!/usr/bin/env python3
"""Admit the fixed build inputs through Roc's verified unbundler.

This is a transport workaround, not a dependency resolver. Original Roc URLs,
compiler selection, XDG/HOME, and Blueprint's separate artifact store stay intact.
Only raw archives may be reused; every seed verifies and unbundles them afresh.
The admitted inventories and primary-source rationale are recorded in issue #32.
"""

import argparse
import ctypes
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import selectors
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
from dataclasses import dataclass
from types import MappingProxyType

from process_cleanup import cleanup_child_group


class AdmissionError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise AdmissionError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


@dataclass(frozen=True)
class Source:
    key: str
    repository: str
    tag: str
    asset_id: int
    content_hash: str
    size: int
    sha256: str
    tar_size: int
    tar_sha256: str
    # Exact regular file inventory: path, content bytes, SHA256. Archive mode is
    # 0644; the official unbundler intentionally creates private 0600 files.
    members: tuple
    role: str = "immutable-source"

    @property
    def archive_name(self):
        return self.content_hash + ".tar.zst"

    @property
    def api_url(self):
        return f"https://api.github.com/repos/{self.repository}/releases/assets/{self.asset_id}"

    @property
    def canonical_url(self):
        return f"https://github.com/{self.repository}/releases/download/{self.tag}/{self.archive_name}"


_APPROVED = (
    Source(
        'font', 'lukewilliamboswell/roc-font', '0.3.0', 872344528,
        '2ofTgesjS6payq9QQBJF3azSxoDW4EEjmvLVYDC8xJN8', 3528089,
        '7f007de06031413bb02f1fb33b50f1c3d80fe29611827e1976899fbfca95fdcc',
        8119296, 'af99aaedaeada5dc7c84bca50ca891206352c5175df0ca5a47b2aa6f7f612853',
        (
            ('main.roc', 26, 'b9485d62d15ecd36e34de8871aef7ac537f67f79609f41087bb4de2e47fc25dd'),
            ('Bytes.roc', 1369, '68bc4576544314280441768b132f33f47b55dc484deaf38fc54ce857d531dc29'),
            ('Face.roc', 42832, '03f100d621fa6a2449c412ac8a47e6d82d9423897668e0487681b5b01a293ef3'),
            ('Font.roc', 46681, '91b503eabfd2f12c898bd1a0be18a57333a918d99bab9245de8271d19b16e607'),
            ('LayoutAnchor.roc', 2257, 'fb9162f4841e1b2a67b5d1acfa1e0cd258a8dc0bf5a339b62a8da5e0b13db6c4'),
            ('LayoutAttachment.roc', 5127, '71ea5cce80bea74d3b625cbf49a664b11309fb1e0f9e86c880ec3b1982f73a8a'),
            ('LayoutCommon.roc', 14699, '7445f8f2f9ef6f79d94fe1a6080d6e51e870ee73099130b0b8534fac577cc83f'),
            ('LayoutCoverage.roc', 2726, '12227d8b85724e91a3563d26d23bf268612d83464929836b232ef4e78d4106d0'),
            ('LayoutCursive.roc', 2017, '4e6e7f25c401713f074bae1a15523128966182e8ba8eedc987e0e88a5429dcd9'),
            ('LayoutGdef.roc', 8957, '2e7fca56932d80a0a299355f337ffcf0005c29bcebce6d81a773b1244b6d6387'),
            ('LayoutGsub.roc', 138677, 'a641e111ff286dc496543ed4e116f63c8af7259ebd3d343cdf28bcb22c3e57af'),
            ('LayoutKerning.roc', 48559, 'a062cc4aa2561d60b6bb8751b58611936165735dbfc1f1afdf62d7f24533e2a4'),
            ('LayoutMark.roc', 6005, '1c10492a2a158594a1066df0352033ff99d4a92ff96604f998242b68c915a09f'),
            ('LayoutVar.roc', 100343, '108d8509d13470ee726b7c1b4fded5ed42d6fcd2d03c5e4945761d49ec809919'),
            ('Sfnt.roc', 4978, 'd5a57630e366775a4e3d60183b0dab092a4f893b2cabdd8149b1b11c841423d8'),
            ('Shaper.roc', 59428, 'b72bd8665b9f64b61681af42803e104f4eeb6d038ae9481abe24fb96fdd9daf0'),
            ('ShaperArabic.roc', 3740, 'a28a512d1046ca04c01ca003b433b75a2c8556a67dcd4e4cc6f75aa2656c5b78'),
            ('ShaperArabicData.roc', 9731, 'ad45e4ae7b0c77a2ac517dd1046c2f6f19b8114e3c89f5a37c283a04d3e07566'),
            ('ShaperIndic.roc', 17042, '9608c5542f6017cb892d6aa0f1f42a876da9f71adb35182304d5b5ad1eb34cbe'),
            ('ShaperIndicData.roc', 2161, '43d8652ac0701a75688e19c093471ad3461f6c816d251220d2f0f85d67ae2cea'),
            ('ShaperLanguages.roc', 21664, '612e6bae83ff34fd904ac4dfc7cb6f4b32f3ee99404fbf76e7f5e96427494181'),
            ('ShaperNormalize.roc', 25671, 'f876d4cfdd193a07a4f95f73a673d45f367da8159c5a2d010634718a64dcc59b'),
            ('ShaperTags.roc', 17910, '3671ee3caf16d38268582295ff60d5410b1a85aedb24435a0f2181374765e33d'),
            ('ShaperThai.roc', 2802, '9d96227f5e91004878b2d39dbe49673e572648d986cc034dcbb1842655fd5f25'),
            ('ShaperUnicode.roc', 19084, '7df79d85351fbcff116d7ba975e5ef49038416d20f8c191dff8f33716b810677'),
            ('ShaperUnicodeData.roc', 103948, '3d20d17ef7e582a0b60d48ee6a581d3608f93405838074808c3ae49aff2395f5'),
            ('Sorted.roc', 4016, '0ee519e6058b5ddc6354d9095a48d7d317a64fa913a1323f029cbe537aa0841f'),
            ('TableCmap.roc', 52988, '689ab7c30c33649da370a4d5e17d7eae93b62fedd5ef8762d88d412476891147'),
            ('TableGlyf.roc', 4220, 'a58a20f4144e526b885b3d21b3d20d8a649468c979abdc21e6c7e3608091fd42'),
            ('TableGlyfPoints.roc', 21359, '71690bbc7e68f799cc4b8ec44103592e6a27f3309ab4b781b26ada865aa5b103'),
            ('TableGvar.roc', 52869, 'de94874ca0ff45997cf05e33e54146011019b6c8d3dda0e796c0c258eb357a5f'),
            ('TableHead.roc', 1769, 'c6ea0737b83ffe6557f4864d2e72fddb2d94893083ec7a704ace6305075121da'),
            ('TableHhea.roc', 859, '0f22312174769eb7377425ddeb8ccc2d25c0033be6aa0670ad1c0ddacca73e5d'),
            ('TableHmtx.roc', 953, '07baa63dea52a221d0de3bbfad51a9cdb2afccf780a8872536427cee04199301'),
            ('TableMath.roc', 26249, 'ca331baafa1025e38c468564d3771d49612b345af9a1a266ab7ba6f21d852d0e'),
            ('TableMaxp.roc', 481, '79274698179c97e00bdf988902191a528bfc9134290fc9bc8ec49da95593ae31'),
            ('TableName.roc', 31955, '6a1050eb1243259e9dc29e9b5f75b58f77a3827cb50cb348869071a40b4ba511'),
            ('TableOs2.roc', 1917, '6085fe551f748a7a0428820134cca91115ff55cc86f74d308ff0708a39cca883'),
            ('TablePost.roc', 23389, 'e047ee4ea9c36930f13485e295a00e92cd3968ad3cc8002f62254877f1ee0a61'),
            ('TableVar.roc', 62580, '7004f64fd18e6573970e060550d7e200f39466e0bf076c4b6cf0296c15969784'),
            ('fonts/FiraCode-Bold.ttf', 319368, '41f6554e845e2f5b70adad3950122334b866aac436793b7742ade600067701be'),
            ('fonts/FiraCode-OFL.txt', 4389, '1d41e10031ab125302780a05ec4c91d218e47db0c7e37cf315cce5e608cdc25c'),
            ('fonts/FiraCode-Regular.ttf', 289624, '5992ab9640e2df491b2f609467b1de60e8bc39b2c28db184342a0592d98f6117'),
            ('fonts/Inter-Bold.ttf', 420428, '288316099b1e0a47a4716d159098005eef7c0066921f34e3200393dbdb01947f'),
            ('fonts/Inter-BoldItalic.ttf', 425296, '948405a16cdc62701da5f4005ed068ca5f4d27061d98f7974ccfc37831d9581d'),
            ('fonts/Inter-Italic.ttf', 417388, 'bbc051dd204b5019a1aa0bc0ae2aa8a05ab13e7a3f979fa357631dc7feb6833a'),
            ('fonts/Inter-OFL.txt', 4380, '262481e844521b326f5ecd053e59b98c8b2da78c8ee1bdbb6e8174305e54935a'),
            ('fonts/Inter-Regular.ttf', 411640, '40d692fce188e4471e2b3cba937be967878f631ad3ebbbdcd587687c7ebe0c82'),
            ('fonts/Merriweather-Bold.ttf', 1195184, '0fc19159c0884ae7798e829db374c3c3e6089088add6d4dcf7b1cd3f2be025b0'),
            ('fonts/Merriweather-BoldItalic.ttf', 1198568, '6f1afa9f6ed1e72f5cf68caeb12b020cff33b9d90a187107d43d2f833e8bcbdd'),
            ('fonts/Merriweather-Italic.ttf', 1197668, '5aeeb670ae1a9a700c07facb560255762575c7d53bb298e39e4269a369fdd69f'),
            ('fonts/Merriweather-OFL.txt', 4438, '715bd349bfa6116f99e351e1548321dcfa25b91df65502d22ca8d624557697d2'),
            ('fonts/Merriweather-Regular.ttf', 1195344, '0b59b4e18ba0b6b59aaf40753e2c839a9fcda43261006e3f08eef1ec03d99b39'),
        ),
    ),
    Source(
        'basic-cli', 'roc-lang/basic-cli', '0.29.0', 877398519,
        '9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC', 23916789,
        '56fe75a1fa52bc45427231ccf098ee877483db6b31c77101482f6d67797d55aa',
        89838080, '928dad8d36043223ccec93095763d2e34fd792cf21e110ab9404d92554f24b4c',
        (
            ('main.roc', 8162, 'fd7a4e01077a92ef33276f29f583bf77158e000b8a872b4674d60ae7b2561b27'),
            ('Cmd.roc', 44710, 'c80c1b54a331c16c170b26f8304171a436ee499317183c6bef77d15a6cd83e2d'),
            ('Duration.roc', 11339, 'fb71d974401ce646451a88c7f8a286e4d531770248452bc9b11a34b053afbf14'),
            ('Env.roc', 6241, 'f6b3fe71f05135eb3c0651fb580c1b5271a8be3d907e5ce7dc45b45fba5b273a'),
            ('File.roc', 14962, 'fee7a768e42bc8159bf90ca7114231d0fbc8cab2f713af595384830f28eac8cf'),
            ('Host.roc', 11992, '5f558b5548b0c697323aaa5ae6567c3cb7d14f8a5605ea597027079808dc63d3'),
            ('Http.roc', 22378, '86072851ae567d68a45265758d09a2550fbf75b66272b2d72c4f90b31ff4cc71'),
            ('IOErr.roc', 2813, '5ba71debd8586386e1f52fd989d8e0a0af33ea2fbf8744847f223e26e44d3d12'),
            ('InternalDateTime.roc', 5443, 'c61499de6f408304e8489e3fdb766678169cace1c963dbeaf4e1e73699401893'),
            ('InternalHttp.roc', 2706, '869386e0e4b5ae0674f542b418f0478fba2c1171e39897d17b2e47aadf26fc63'),
            ('InternalSqlite.roc', 838, '8f0eb4b9b852aae0926743218630bbaef756aac26da2898ee1ad1b19f69a47e4'),
            ('InternalUtf16.roc', 6195, 'b76e175195d9b66808dbf984e32637605d701d0285bd770a4eb6d5e458924125'),
            ('LICENSE', 1915, '26285f30ae3d8c53a4dc1db652a8a7b8c7a4a0283946ae3d35774b1c8e543178'),
            ('Locale.roc', 8742, '35d5802ca51abe3c4b9d3a090de74a042dc2a539afb74e70528992e81c34112b'),
            ('Monotonic.roc', 1727, 'b0779287fc5c15f7d19ea7ed7e9456ebbebaafca7de333202fe8a205a999e52d'),
            ('OsStr.roc', 15890, '3fbc8e0304729339f4f77e8e815d61843f00b0abed0f112b5bb08ce12e8c11c5'),
            ('Path.roc', 51056, '813672eb30ed2c5d7159dcfe96a2634d5fed5f8cefd9d641a5349f17d25f554b'),
            ('Random.roc', 1202, 'b57d3fb8a038fc94bb039634eddb4cf9aaf8d2b10b56101ca60ed15769688c12'),
            ('Resource.roc', 1036, 'c0b37e548cbcb9614dad3de6593b66024fe2215eb0775491997fb39ee571f7d7'),
            ('Signal.roc', 2341, '04e744ee9d214984d718f34d65c8960beb1f04d0d2f619427c66e7e42afc3e86'),
            ('Sleep.roc', 2977, '9d956b2f78282408256d0158ba48d9b9906293c62e427203ea6173531d016f30'),
            ('Sqlite.roc', 36817, '7216d63e0e4f8680ddbc2a1a6de32a56bf9eb207fbf69ad2dcc0cde0625b786e'),
            ('Stderr.roc', 2002, '92d52b3c419764500c6e0b91493fd76c92a98f04183ca4888e2d087c410d0cba'),
            ('Stdin.roc', 5905, '02d6270830034e18f2adbf7d5a5bc1cf41b47f843b3fdeda2bb2399173ee1ec9'),
            ('Stdout.roc', 2007, 'bbff25c5282934e899bb7b5d067a16999c22661685a24da43a1410bb2ee89ba2'),
            ('System.roc', 1751, '52b879a83b99f4484d7a580ad48dca4baeeb3d19843e55d8129ab7e12b8e3f19'),
            ('THIRD_PARTY_LICENSES.md', 238476, '402a6c9dfe45df71ee43fd483bf454de3e751c57884d0145ce4fe6c89ebb55df'),
            ('Tcp.roc', 18821, '60fcc5cb57323e79883a9d6d05244409bbfdedc7001c022947c7e46b39acc0c4'),
            ('Tls.roc', 3759, '76be92cf3680527853e6ec701c3c9863bdbb6c5fac3e376aa3dd3633f0df2e3c'),
            ('Tty.roc', 3056, '5780ee0b53e491a2e3778b4d819999eb24d65b21a1fd1a6b6d78cd8080cd53a3'),
            ('UnixSocket.roc', 15784, 'a43b99be14ae0b3d179353bf62cb48e7d794dd6369805bce37415c71457254d5'),
            ('Url.roc', 37101, 'ddf10a2047af3c30322d4d74caa51e5901920fe357adec8d9f0378283af572ce'),
            ('Utc.roc', 10303, 'b960c12cb715b5e8f2ce7f7a11f9e43c1ae89074b82b4c568abcffedb369b62e'),
            ('targets/arm64mac/libhost.a', 12087088, '2d378e147eabd8a8f515cdb974b9694aa8da279a64f4f296fe98ae84996d0b43'),
            ('targets/arm64musl/LINKER_INPUTS.json', 3150, '58404f5cc78f8d9eb291fa67545f216f96941dab47cd62e9aa3155afcb8f9cd4'),
            ('targets/arm64musl/libc.a', 9016108, '29422237a038f967575982f49520716d56220099f2d397704d94d024bf17b21e'),
            ('targets/arm64musl/libhost.a', 11081974, '4203f71dfaf0ac00091fe7ee3985bc21dc6b7d457e3d39afa71bc67bff3c1be9'),
            ('targets/arm64musl/libunwind.a', 344130, '788ae40461cba9a5a425ac22bba9440306fe041ee5cfd3789ddee604156e83a3'),
            ('targets/arm64musl/licenses/libunwind-LICENSE.TXT', 16706, 'b5efebcaca80879234098e52d1725e6d9eb8fb96a19fce625d39184b705f7b6d'),
            ('targets/arm64musl/licenses/musl-COPYRIGHT.txt', 6196, 'b870108ec5e7790e9f9919064f1b9421d62d5f9b0e6c230c6adf7ea2da62e97b'),
            ('targets/arm64musl/licenses/zig-LICENSE.txt', 1080, '5c537d6853e005298a285d508cff9ac7192cea23576c840d485b2b586a7ff177'),
            ('targets/arm64musl/rcrt1.o', 12008, 'bcc4ddca200e6a8a0069a3f4a3066414f150c55f68802d973506ef440cf36c31'),
            ('targets/x64mac/libhost.a', 12350232, '1ab148f98aa44664e64420a9e850167466e1cc6ad044f90144cc3ca2b442b327'),
            ('targets/x64musl/LINKER_INPUTS.json', 3148, '6dff106e3ba710590622a3900bd5f5bb3fa5235768723c808f7022fce35adcf0'),
            ('targets/x64musl/libc.a', 8538374, '0575ab9542e6faa7f09271478a6b257e6f44334d9c8cd605d94453e52d6f3711'),
            ('targets/x64musl/libhost.a', 11016500, '247a446967a33a92a98bafb37224cd1e99dd02a5dc36bf6f154eddfbb075ba18'),
            ('targets/x64musl/libunwind.a', 313346, '99bb43428246200d61e7b62c99134cdb4b9712b130db14cf107d889be2200bed'),
            ('targets/x64musl/licenses/libunwind-LICENSE.TXT', 16706, 'b5efebcaca80879234098e52d1725e6d9eb8fb96a19fce625d39184b705f7b6d'),
            ('targets/x64musl/licenses/musl-COPYRIGHT.txt', 6196, 'b870108ec5e7790e9f9919064f1b9421d62d5f9b0e6c230c6adf7ea2da62e97b'),
            ('targets/x64musl/licenses/zig-LICENSE.txt', 1080, '5c537d6853e005298a285d508cff9ac7192cea23576c840d485b2b586a7ff177'),
            ('targets/x64musl/rcrt1.o', 11704, '4594f82520509e2abdae76fedb2eb07887c1e1068f3b8fc167892e08706ea7e8'),
            ('targets/x64win/LINKER_INPUTS.json', 3178, 'e2146f10694cfa1194d0700adf861a4cebcfa1f492d7dcc466213662c2dca974'),
            ('targets/x64win/PROVENANCE.json', 371037, 'a58eda00a7c294c6861b3aee958b97e5d8044de18fa0c7023dd1ceb072c93919'),
            ('targets/x64win/RUNTIME_PROVENANCE.json', 293896, '1ee4de7e61f96771ddd9b7a06331557767d806432fbac2a82370fe2ac1f77c38'),
            ('targets/x64win/host.lib', 17920928, 'f7e75d0355c1df12a3849abd0e89fb9f5182586b044c0b6c25ea5c185e3df68e'),
            ('targets/x64win/licenses/basic-cli-UPL-1.0.txt', 1998, '6aee707cfae2fd84132a344c3a4630ff2780f9c543beb55673442e46a81b0103'),
            ('targets/x64win/licenses/cargo/bytes-1.12.1/LICENSE', 1055, '45f522cacecb1023856e46df79ca625dfc550c94910078bd8aec6e02880b3d42'),
            ('targets/x64win/licenses/cargo/cfg-if-1.0.3/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/cfg-if-1.0.3/LICENSE-MIT', 1057, '378f5840b258e2779c39418f3f2d7b2ba96f1c7917dd6be0713f88305dbda397'),
            ('targets/x64win/licenses/cargo/equivalent-1.0.2/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/equivalent-1.0.2/LICENSE-MIT', 1049, '7365cc8878a1d7ce155a58c4ca09c3d7a6be413efa5334a80ea842912b669349'),
            ('targets/x64win/licenses/cargo/fastrand-2.5.0/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/fastrand-2.5.0/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/fnv-1.0.7/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/fnv-1.0.7/LICENSE-MIT', 1056, '65fdb6c76cd61612070c066eec9ecdb30ee74fb27859d0d9af58b9f499fd0c3e'),
            ('targets/x64win/licenses/cargo/futures-0.3.31/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-0.3.31/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/futures-channel-0.3.31/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-channel-0.3.31/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/futures-channel-0.3.31/SOURCE-NOTICES.txt', 4056, '592b6b99c5c6517a2e9f05365a94f5e84f010b706ec97a0c66faf203e81a2d1c'),
            ('targets/x64win/licenses/cargo/futures-core-0.3.32/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-core-0.3.32/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/futures-executor-0.3.31/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-executor-0.3.31/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/futures-io-0.3.34/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-io-0.3.34/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/futures-macro-0.3.31/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-macro-0.3.31/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/futures-sink-0.3.34/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-sink-0.3.34/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/futures-task-0.3.32/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-task-0.3.32/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/futures-util-0.3.31/LICENSE-APACHE', 10874, '275c491d6d1160553c32fd6127061d7f9606c3ea25abfad6ca3f6ed088785427'),
            ('targets/x64win/licenses/cargo/futures-util-0.3.31/LICENSE-MIT', 1094, '6652c868f35dfe5e8ef636810a4e576b9d663f3a17fb0f5613ad73583e1b88fd'),
            ('targets/x64win/licenses/cargo/getrandom-0.2.16/LICENSE-APACHE', 10849, 'aaff376532ea30a0cd5330b9502ad4a4c8bf769c539c87ffe78819d188a18ebf'),
            ('targets/x64win/licenses/cargo/getrandom-0.2.16/LICENSE-MIT', 1130, '42fa16951ce7f24b5a467a40e5b449a1d41e662f97ca779864f053f39e097737'),
            ('targets/x64win/licenses/cargo/getrandom-0.3.4/LICENSE-APACHE', 10849, 'aaff376532ea30a0cd5330b9502ad4a4c8bf769c539c87ffe78819d188a18ebf'),
            ('targets/x64win/licenses/cargo/getrandom-0.3.4/LICENSE-MIT', 1130, '29e9fe5074bd27e0e5d5d110394fbbcd841baee2651a3c4b4560a632702cede4'),
            ('targets/x64win/licenses/cargo/hashbrown-0.17.1/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/hashbrown-0.17.1/LICENSE-MIT', 1060, 'ff8f68cb076caf8cefe7a6430d4ac086ce6af2ca8ce2c4e5a2004d4552ef52a2'),
            ('targets/x64win/licenses/cargo/http-1.3.1/LICENSE-APACHE', 10835, '8bb1b50b0e5c9399ae33bd35fab2769010fa6c14e8860c729a52295d84896b7a'),
            ('targets/x64win/licenses/cargo/http-1.3.1/LICENSE-MIT', 1059, 'dc91f8200e4b2a1f9261035d4c18c33c246911a6c0f7b543d75347e61b249cff'),
            ('targets/x64win/licenses/cargo/http-body-1.0.1/LICENSE', 1083, 'cddabf8adc6ccd6c3e68f5d71eac9fae3094116623cf23a46af0a5fd6b8ee813'),
            ('targets/x64win/licenses/cargo/http-body-util-0.1.3/LICENSE', 1083, 'b843fb7430efdf9732c834b6814beda44fccf3f0ddf7c9e030b39da17f6b159c'),
            ('targets/x64win/licenses/cargo/httparse-1.10.1/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/httparse-1.10.1/LICENSE-MIT', 1063, '391a5396cec6230bfabd4ef4eb2350eb895bc5efce377a2218f5702ed020d3e3'),
            ('targets/x64win/licenses/cargo/hyper-1.6.0/LICENSE', 1062, '8f2eee700f56dd8b381d92dc5b136befe09f90e186f2c1c8414a70c4c7534550'),
            ('targets/x64win/licenses/cargo/hyper-rustls-0.27.6/LICENSE', 292, 'd1ef92123fc699442e1e8d971fe84921947efc8d9a1249ab037f1e661a972a6d'),
            ('targets/x64win/licenses/cargo/hyper-rustls-0.27.6/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/hyper-rustls-0.27.6/LICENSE-ISC', 775, '7cfafc877eccc46c0e346ccbaa5c51bb6b894d2b818e617d970211e232785ad4'),
            ('targets/x64win/licenses/cargo/hyper-rustls-0.27.6/LICENSE-MIT', 1082, '709e3175b4212f7b13aa93971c9f62ff8c69ec45ad8c6532a7e0c41d7a7d6f8c'),
            ('targets/x64win/licenses/cargo/hyper-util-0.1.12/LICENSE', 1062, '9e0a97848ea543aef745c98e84fde696a9a3e0735538f6daefdd3cb1942effc1'),
            ('targets/x64win/licenses/cargo/indexmap-2.14.2/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/indexmap-2.14.2/LICENSE-MIT', 1049, 'ecc269ef87fd38a1d98e30bfac9ba964a9dbd9315c3770fed98d4d7cb5882055'),
            ('targets/x64win/licenses/cargo/itoa-1.0.15/LICENSE-APACHE', 9723, '62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a'),
            ('targets/x64win/licenses/cargo/itoa-1.0.15/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/libc-0.2.180/LICENSE-APACHE', 9723, '62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a'),
            ('targets/x64win/licenses/cargo/libc-0.2.180/LICENSE-MIT', 1076, 'a8d47ff51ca256f56a8932dba07660672dbfe3004257ca8de708aac1415937a1'),
            ('targets/x64win/licenses/cargo/libsqlite3-sys-0.33.0/LICENSE', 1067, 'c10c1f27337546471e5f7e4e97fdd398b35b9d4e126115dcd22de8d8e65abf6f'),
            ('targets/x64win/licenses/cargo/libsqlite3-sys-0.33.0/SOURCE-NOTICES.txt', 29391, 'e0bc6bd4599ccb5ba52bb49cd5d3f194daf7cedb606cbde0af2015fdacfbc5d6'),
            ('targets/x64win/licenses/cargo/libsqlite3-sys-0.33.0/sqlcipher/LICENSE', 1467, 'ea4fcb309f14a22065e1ea45362d494d320012249ed865fe9c7c0946db754131'),
            ('targets/x64win/licenses/cargo/memchr-2.7.4/COPYING', 126, '01c266bced4a434da0051174d6bee16a4c82cf634e2679b6155d40d75012390f'),
            ('targets/x64win/licenses/cargo/memchr-2.7.4/LICENSE-MIT', 1081, '0f96a83840e146e43c0ec96a22ec1f392e0680e6c1226e6f3ba87e0740af850f'),
            ('targets/x64win/licenses/cargo/memchr-2.7.4/UNLICENSE', 1211, '7e12e5df4bae12cb21581ba157ced20e1986a0508dd10d0e8a4ab9a4cf94e85c'),
            ('targets/x64win/licenses/cargo/mio-1.0.4/LICENSE', 1082, '07919255c7e04793d8ea760d6c2ce32d19f9ff02bdbdde3ce90b1e1880929a9b'),
            ('targets/x64win/licenses/cargo/once_cell-1.21.3/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/once_cell-1.21.3/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/pin-project-lite-0.2.16/LICENSE-APACHE', 10174, '0d542e0c8804e39aa7f37eb00da5a762149dc682d7829451287e11b938e94594'),
            ('targets/x64win/licenses/cargo/pin-project-lite-0.2.16/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/pin-utils-0.1.0/LICENSE-APACHE', 10841, 'a4db788775cb25f2da419a7ccd3f1f89c3d2cfa8748fb25257596b88183b4c77'),
            ('targets/x64win/licenses/cargo/pin-utils-0.1.0/LICENSE-MIT', 1065, '28802412d2bfbafe432b305634413b41a984d30fba0df41d30aa2c8a2077c5b1'),
            ('targets/x64win/licenses/cargo/proc-macro2-1.0.101/LICENSE-APACHE', 9723, '62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a'),
            ('targets/x64win/licenses/cargo/proc-macro2-1.0.101/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/process-wrap-10.0.0/LICENSE-APACHE', 9723, '62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a'),
            ('targets/x64win/licenses/cargo/process-wrap-10.0.0/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/quote-1.0.41/LICENSE-APACHE', 9723, '62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a'),
            ('targets/x64win/licenses/cargo/quote-1.0.41/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/ring-0.17.14/LICENSE', 499, 'b3d734001a94efff3579978d953391aa7115f877657d25eb54037a43875d078a'),
            ('targets/x64win/licenses/cargo/ring-0.17.14/LICENSE-BoringSSL', 14870, '005fc765ddc5115da796cca915baa9557abae13ff35e0a47c47affc56f6c414d'),
            ('targets/x64win/licenses/cargo/ring-0.17.14/LICENSE-other-bits', 731, 'f025ccfb7dfb6bdfedc75ca0f67acc69e6fb4998143d834f7c2f38a29989680f'),
            ('targets/x64win/licenses/cargo/ring-0.17.14/SOURCE-NOTICES.txt', 593549, '7c2647316b06e04dcd3fc536021f641a80dbd3d2b7b61b646034c1657235c656'),
            ('targets/x64win/licenses/cargo/ring-0.17.14/src/polyfill/once_cell/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/ring-0.17.14/src/polyfill/once_cell/LICENSE-MIT', 1022, '6ee2ed6c77710de911761acd5fc1ad1da00f476beb1a7ef27e78c2d1858deafc'),
            ('targets/x64win/licenses/cargo/ring-0.17.14/third_party/fiat/LICENSE', 638, '9eacbcb81be660840c714a560a9d65ba07913db98dd4baf969f78dd499fdd60f'),
            ('targets/x64win/licenses/cargo/roc_host-0.29.0/LICENSE', 1932, '6a04bc7629df467cad511bed637e48d2d5b12d456b7d39a1b6508474d4875a82'),
            ('targets/x64win/licenses/cargo/rustls-0.23.46/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/rustls-0.23.46/LICENSE-ISC', 775, '7cfafc877eccc46c0e346ccbaa5c51bb6b894d2b818e617d970211e232785ad4'),
            ('targets/x64win/licenses/cargo/rustls-0.23.46/LICENSE-MIT', 1082, '709e3175b4212f7b13aa93971c9f62ff8c69ec45ad8c6532a7e0c41d7a7d6f8c'),
            ('targets/x64win/licenses/cargo/rustls-pki-types-1.12.0/LICENSE-APACHE', 10835, '45fd05c4865e7c350b98ad7ac50e1b15462d49af4a91e9b0c9dd933dc9a69742'),
            ('targets/x64win/licenses/cargo/rustls-pki-types-1.12.0/LICENSE-MIT', 1080, '9117d922e667125508dde62b02c1f57ed22f5ad21eb536aa2e2d99e1c796e639'),
            ('targets/x64win/licenses/cargo/rustls-webpki-0.103.15/LICENSE', 916, '5b698ca13897be3afdb7174256fa1574f8c6892b8bea1a66dd6469d3fe27885a'),
            ('targets/x64win/licenses/cargo/rustls-webpki-0.103.15/SOURCE-NOTICES.txt', 58080, 'e6fc87f4e7dc84db526afdfd5c0b19c0f2899d928f000dd6df4c73bd4aaa8cd5'),
            ('targets/x64win/licenses/cargo/same-file-1.0.6/COPYING', 126, '01c266bced4a434da0051174d6bee16a4c82cf634e2679b6155d40d75012390f'),
            ('targets/x64win/licenses/cargo/same-file-1.0.6/LICENSE-MIT', 1081, 'cb3c929a05e6cbc9de9ab06a4c57eeb60ca8c724bef6c138c87d3a577e27aa14'),
            ('targets/x64win/licenses/cargo/same-file-1.0.6/UNLICENSE', 1211, '7e12e5df4bae12cb21581ba157ced20e1986a0508dd10d0e8a4ab9a4cf94e85c'),
            ('targets/x64win/licenses/cargo/slab-0.4.12/LICENSE', 1055, '8ce0830173fdac609dfb4ea603fdc002c2f4af0dc9b1a005653f5da9cf534b18'),
            ('targets/x64win/licenses/cargo/smallvec-1.15.1/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/smallvec-1.15.1/LICENSE-MIT', 1072, '0b28172679e0009b655da42797c03fd163a3379d5cfa67ba1f1655e974a2a1a9'),
            ('targets/x64win/licenses/cargo/socket2-0.5.10/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/socket2-0.5.10/LICENSE-MIT', 1057, '378f5840b258e2779c39418f3f2d7b2ba96f1c7917dd6be0713f88305dbda397'),
            ('targets/x64win/licenses/cargo/socket2-0.5.10/SOURCE-NOTICES.txt', 15418, 'ef5d61211ec492708cf8835b55f846bc05b90ed61653f6f9c44361145523f693'),
            ('targets/x64win/licenses/cargo/subtle-2.6.1/LICENSE', 1582, 'd1fc1bc0d155df60b2e7705b6b2ae02a05c96f948e1cec6e2fb86360b09f346b'),
            ('targets/x64win/licenses/cargo/subtle-2.6.1/SOURCE-NOTICES.txt', 4444, 'b8ed74b347c25415d603cf12ec615ecfcd41da6bb5c0812bb85f9d93cabd461c'),
            ('targets/x64win/licenses/cargo/syn-2.0.106/LICENSE-APACHE', 9723, '62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a'),
            ('targets/x64win/licenses/cargo/syn-2.0.106/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/sys-locale-0.3.2/LICENSE-APACHE', 11357, 'c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4'),
            ('targets/x64win/licenses/cargo/sys-locale-0.3.2/LICENSE-MIT', 1066, '5cc390ab5e5e6507f467368cbab1297552d64bfd863f4b496c7928508bcfefd8'),
            ('targets/x64win/licenses/cargo/tempfile-3.23.0/LICENSE-APACHE', 10847, 'a60eea817514531668d7e00765731449fe14d059d3249e0bc93b36de45f759f2'),
            ('targets/x64win/licenses/cargo/tempfile-3.23.0/LICENSE-MIT', 1056, '8b427f5bc501764575e52ba4f9d95673cf8f6d80a86d0d06599852e1a9a20a36'),
            ('targets/x64win/licenses/cargo/tempfile-3.23.0/SOURCE-NOTICES.txt', 5750, '335bc1ce05c1ff68163abcec7348e7c4c29234392fb76e8e71ca2cce83696af2'),
            ('targets/x64win/licenses/cargo/tokio-1.45.0/LICENSE', 1070, '253cd04c6714889df2d32f3f64d669179a1c95c76ac43c40882c52eb06bc3552'),
            ('targets/x64win/licenses/cargo/tokio-macros-2.5.0/LICENSE', 1102, '0b83dc40cba89b9922bb84b0a9c7d2768ce37c1d7e138b7424fd4549915778c9'),
            ('targets/x64win/licenses/cargo/tokio-rustls-0.26.4/LICENSE-APACHE', 10832, 'cc117d90b498b32b11a886f279b359da16a73c3b01efbb2f5cc004b20262334e'),
            ('targets/x64win/licenses/cargo/tokio-rustls-0.26.4/LICENSE-MIT', 1056, 'e20fa2b8e0a2565f24a792b94b4bf4b6c2b9d36f781d8a9516e218a036e6677a'),
            ('targets/x64win/licenses/cargo/tower-service-0.3.3/LICENSE', 1062, '4249c8e6c5ebb85f97c77e6457c6fafc1066406eb8f1ef61e796fbdc5ff18482'),
            ('targets/x64win/licenses/cargo/tracing-0.1.41/LICENSE', 1062, '898b1ae9821e98daf8964c8d6c7f61641f5f5aa78ad500020771c0939ee0dea1'),
            ('targets/x64win/licenses/cargo/tracing-attributes-0.1.31/LICENSE', 1062, '898b1ae9821e98daf8964c8d6c7f61641f5f5aa78ad500020771c0939ee0dea1'),
            ('targets/x64win/licenses/cargo/tracing-core-0.1.34/LICENSE', 1062, '898b1ae9821e98daf8964c8d6c7f61641f5f5aa78ad500020771c0939ee0dea1'),
            ('targets/x64win/licenses/cargo/tracing-core-0.1.34/src/spin/LICENSE', 1085, '58545fed1565e42d687aecec6897d35c6d37ccb71479a137c0deb2203e125c79'),
            ('targets/x64win/licenses/cargo/try-lock-0.2.5/LICENSE', 1096, 'c816a0749cdc6bf062a5111c159723de51b2bfac66a1dac2655abd9e6b1583eb'),
            ('targets/x64win/licenses/cargo/unicode-ident-1.0.19/LICENSE-APACHE', 9723, '62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a'),
            ('targets/x64win/licenses/cargo/unicode-ident-1.0.19/LICENSE-MIT', 1023, '23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3'),
            ('targets/x64win/licenses/cargo/unicode-ident-1.0.19/LICENSE-UNICODE', 1995, 'f7db81051789b729fea528a63ec4c938fdcb93d9d61d97dc8cc2e9df6d47f2a1'),
            ('targets/x64win/licenses/cargo/untrusted-0.9.0/LICENSE.txt', 769, '7abd9b6960dcf7d4d0a48606a5b71bfe37d472db68d70637f3a58a56785f1621'),
            ('targets/x64win/licenses/cargo/untrusted-0.9.0/SOURCE-NOTICES.txt', 15505, 'd470cd2efb3ee6e22f1560a3272853a79ffe89220b0aba5eac44c3272734f018'),
            ('targets/x64win/licenses/cargo/want-0.3.1/LICENSE', 1063, 'a65f5d0a945d267751344c95665945b90c030ea107faf5c85d518929886187da'),
            ('targets/x64win/licenses/cargo/webpki-roots-1.0.8/LICENSE', 2371, 'e271993808fec50ab29350b39539cdec611a9103f827e0aa26d61da70e2d33f8'),
            ('targets/x64win/licenses/cargo/winapi-util-0.1.11/COPYING', 126, '01c266bced4a434da0051174d6bee16a4c82cf634e2679b6155d40d75012390f'),
            ('targets/x64win/licenses/cargo/winapi-util-0.1.11/LICENSE-MIT', 1081, 'cb3c929a05e6cbc9de9ab06a4c57eeb60ca8c724bef6c138c87d3a577e27aa14'),
            ('targets/x64win/licenses/cargo/winapi-util-0.1.11/UNLICENSE', 1211, '7e12e5df4bae12cb21581ba157ced20e1986a0508dd10d0e8a4ab9a4cf94e85c'),
            ('targets/x64win/licenses/cargo/windows-0.62.2/SOURCE-NOTICES.txt', 5860, '8d281628c155b539fa499ec7a2073c93d762dd105dcc3c01836d0a9d510023e9'),
            ('targets/x64win/licenses/cargo/windows-0.62.2/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-0.62.2/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-collections-0.3.2/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-collections-0.3.2/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-core-0.62.2/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-core-0.62.2/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-future-0.3.2/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-future-0.3.2/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-implement-0.60.2/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-implement-0.60.2/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-interface-0.59.3/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-interface-0.59.3/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-link-0.2.1/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-link-0.2.1/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-numerics-0.3.1/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-numerics-0.3.1/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-result-0.4.1/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-result-0.4.1/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-strings-0.5.1/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-strings-0.5.1/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-sys-0.52.0/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-sys-0.52.0/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-sys-0.59.0/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-sys-0.59.0/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-targets-0.52.6/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-targets-0.52.6/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows-threading-0.2.1/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows-threading-0.2.1/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/windows_x86_64_msvc-0.52.6/license-apache-2.0', 11351, 'c16f8dcf1a368b83be78d826ea23de4079fe1b4469a0ab9ee20563f37ff3d44b'),
            ('targets/x64win/licenses/cargo/windows_x86_64_msvc-0.52.6/license-mit', 1141, 'c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383'),
            ('targets/x64win/licenses/cargo/zeroize-1.8.2/LICENSE-APACHE', 11358, 'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30'),
            ('targets/x64win/licenses/cargo/zeroize-1.8.2/LICENSE-MIT', 1095, '0b04ee3ce0021a922f43f37a17fee09a5a1ee6d1f4e149d5bf75b72395a49c72'),
            ('targets/x64win/licenses/mingw-w64-ZPL-2.1.txt', 2326, '99a69660981156c21336fdb5661f89341b013c94e4bf9e1c7467b4745718397f'),
            ('targets/x64win/licenses/roc-UPL-1.0.txt', 1880, 'a71f5f17762cc8ac7a5435fe9810e029dc937d379d216fa7630a2775d42eb833'),
            ('targets/x64win/licenses/rust/COPYRIGHT-library.html', 279302, '0a65bb747c49c7bb816cbc7188319bd6e4e8d08091c1190b8a3c0971c47968ed'),
            ('targets/x64win/licenses/zig-MIT.txt', 1080, '5c537d6853e005298a285d508cff9ac7192cea23576c840d485b2b586a7ff177'),
            ('targets/x64win/windows_support.lib', 3919390, 'c1cf2a02b43565556d6962188032c39460a755cc158a09da8b478d4812133a82'),
        ),
        'immutable-platform',
    ),
    Source(
        'legacy-http', 'roc-lang/http', '1.0.0', 467808634,
        '6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS', 1830,
        'e9efaa950e72f6f76cdf6eaf00424572fa69b04ba612732357ac0453678f02b4',
        10752, '6c1c34fef40982c82b1af7700bca8bd0eed42309d58d47d42e8fa1d9081aca11',
        (
            ('main.roc', 61, '03c462daa3a252e6a5acc4bf1b9d1b3df7ae33b1d58d3bbad5bab128003043d4'),
            ('Method.roc', 990, '063c6f5c01e6e0807237b2a6856db25e093ade9eb7e8374f887266ed4974c2b1'),
            ('Request.roc', 2665, '52a99de37d07683b7e1826b57321533166f535d8c9f4ed80072d1172c4d9fa56'),
            ('Response.roc', 1942, 'a1bf7cdc02d8d1b0d839e3eb875d7ed1be1641a9460c46c9ad3b3467c84744c0'),
            ('Header.roc', 333, '3fd770687e99c16ec189a8b31965a0a508cadfb3bcd9b1a729cd9885dcb86482'),
        ),
        'legacy-transitive',
    ),
)

SOURCES = MappingProxyType({source.key: source for source in _APPROVED})


def checked_source(source):
    require(isinstance(source, Source) and source in _APPROVED,
            "source descriptor is not one of the fixed admitted inputs")
    return source


def token_free_environment(environment=None):
    # No auth discovery, curlrc, netrc, gh config or tokens are used. Keep the
    # supplied compiler/cache environment, including XDG, HOME and RA_COMPILER.
    source = os.environ if environment is None else environment
    return {key: value for key, value in source.items()
            if not key.startswith(("GH_", "GITHUB_")) and key != "GH_TOKEN"}


def safe_diagnostic(data, environment=None):
    environment = os.environ if environment is None else environment
    text = data.decode(errors="replace")
    for key, value in environment.items():
        if value and key.startswith(("GH_", "GITHUB_")) and any(
                marker in key for marker in ("TOKEN", "SECRET", "PASSWORD", "CREDENTIAL")):
            text = text.replace(value, "[REDACTED]")
    return json.dumps(text[:2048])


def run_bounded(command, maximum, seconds=60, cwd=None, environment=None):
    """Bound both streams and the whole process group, including pipe holders."""
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               env=token_free_environment(environment), cwd=cwd,
                               start_new_session=True)
    selector = selectors.DefaultSelector()
    streams = {"stdout": bytearray(), "stderr": bytearray()}
    deadline = time.monotonic() + seconds
    try:
        selector.register(process.stdout, selectors.EVENT_READ, "stdout")
        selector.register(process.stderr, selectors.EVENT_READ, "stderr")
        while selector.get_map():
            remaining = deadline - time.monotonic()
            require(remaining > 0, "child process deadline exceeded")
            for key, _ in selector.select(remaining):
                limit = maximum if key.data == "stdout" else 8192
                chunk = os.read(key.fileobj.fileno(), min(65536, limit - len(streams[key.data]) + 1))
                if not chunk:
                    selector.unregister(key.fileobj)
                    continue
                streams[key.data].extend(chunk)
                require(len(streams[key.data]) <= limit, f"child {key.data} bound exceeded")
        try:
            process.wait(timeout=max(0.001, deadline - time.monotonic()))
        except subprocess.TimeoutExpired as error:
            raise AdmissionError("child process deadline exceeded") from error
        require(process.returncode == 0,
                f"child process failed: reason=exit code={process.returncode} "
                f"stderr={safe_diagnostic(bytes(streams['stderr']), environment)}")
        return bytes(streams["stdout"])
    finally:
        cleanup_child(process, selector)


def cleanup_child(process, selector):
    try:
        cleanup_child_group(process, selector)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise AdmissionError("child process cleanup failed") from error


_DARWIN_ROOT_ALIASES = ((Path("/var"), Path("/private/var")),
                        (Path("/tmp"), Path("/private/tmp")))


def physical_system_root(path):
    # macOS creates temporary roots through these two system aliases. Map only
    # their leading component, only after proving the exact system link target.
    # No caller-selected link or nested alias is resolved here.
    if sys.platform == "darwin":
        for alias, physical in _DARWIN_ROOT_ALIASES:
            if path == alias or alias in path.parents:
                if alias.is_symlink():
                    target = Path(os.readlink(alias))
                    if not target.is_absolute():
                        target = alias.parent / target
                    require(target == physical, "unexpected macOS system alias target")
                    return physical / path.relative_to(alias)
    return path


def safe_directory(path):
    """Create missing directories, refusing symlinks at every component."""
    path = Path(path)
    require(path.is_absolute() and ".." not in path.parts, "directory must be an absolute canonical path")
    path = physical_system_root(path)
    current = Path(path.anchor)
    for part in path.parts[1:]:
        current /= part
        try:
            current.mkdir(mode=0o700)
        except FileExistsError:
            pass
        require(stat.S_ISDIR(current.lstat().st_mode), "directory component is a symlink or non-directory")
    return path


def absent(path):
    require(not os.path.lexists(path), f"refusing existing source slot or sidecar: {path.name}")


def atomic_insert(source, destination):
    """Rename without replacing even an empty racing destination directory."""
    library = ctypes.CDLL(None, use_errno=True)
    if sys.platform.startswith("linux") and hasattr(library, "renameat2"):
        rename = library.renameat2
        rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        rename.restype = ctypes.c_int
        result = rename(-100, os.fsencode(source), -100, os.fsencode(destination), 1)  # RENAME_NOREPLACE
    elif sys.platform == "darwin" and hasattr(library, "renamex_np"):
        rename = library.renamex_np
        rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        rename.restype = ctypes.c_int
        result = rename(os.fsencode(source), os.fsencode(destination), 4)  # RENAME_EXCL
    else:
        raise AdmissionError("platform lacks a supported no-replace atomic rename")
    if result:
        raise AdmissionError(f"atomic source insertion failed (errno {ctypes.get_errno()})")


def verified_raw(path, source):
    checked_source(source)
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError as error:
        raise AdmissionError("raw archive is missing, unsafe or unreadable") from error
    with os.fdopen(descriptor, "rb") as stream:
        info = os.fstat(stream.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "raw archive must be one regular file")
        require(info.st_size == source.size, "raw archive size mismatch")
        data = stream.read(source.size + 1)
    require(len(data) == source.size and sha(data) == source.sha256, "raw archive digest/size mismatch")
    return data


def prepare(source, directory):
    checked_source(source)
    directory = safe_directory(directory)
    if source.role == "legacy-transitive":
        verify_legacy_parent(directory)
    destination = directory / source.archive_name
    if os.path.lexists(destination):
        verified_raw(destination, source)
        return destination
    # --disable must be first: neither curlrc nor netrc nor auth environment is
    # consulted. Both the URL and byte bounds come only from fixed descriptors.
    url = source.canonical_url
    command = ["curl", "--disable", "--no-netrc", "--fail", "--silent", "--show-error",
               "--location", "--proto", "=https", "--proto-redir", "=https", "--max-redirs", "3",
               "--connect-timeout", "10", "--max-time", "60", "--max-filesize", str(source.size),
               "--header", "Accept: application/octet-stream", url]
    try:
        data = run_bounded(command, source.size)
    except AdmissionError as error:
        raise AdmissionError(f"prepare source={source.key} asset={source.asset_id}: {error}") from error
    require(len(data) == source.size and sha(data) == source.sha256, "download digest/size mismatch")
    with tempfile.TemporaryDirectory(prefix=".source-download-", dir=directory) as temporary:
        pending = Path(temporary) / source.archive_name
        with pending.open("xb") as stream:
            os.chmod(pending, 0o600)
            stream.write(data)
        atomic_insert(pending, destination)
    return destination


def inspect_tar(data, members):
    """Inspect data only; extraction is exclusively the trusted Roc command."""
    expected = {name: (size, digest) for name, size, digest in members}
    require(len(expected) == len(members), "duplicate admitted inventory path")
    observed = set()
    total = 0
    try:
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:") as archive:
            for member in archive:
                name = member.name
                require(name and not name.startswith("/") and "\\" not in name
                        and str(PurePosixPath(name)) == name and ".." not in PurePosixPath(name).parts,
                        "unsafe archive member path")
                require(member.isreg() and member.type in (tarfile.REGTYPE, tarfile.AREGTYPE)
                        and not member.linkname and not member.pax_headers, "archive member is not a plain regular file")
                require(member.mode == 0o644, "archive member mode mismatch")
                require(name not in observed, "duplicate archive path")
                require(name in expected and len(observed) < len(expected), "unexpected archive member")
                size, digest = expected[name]
                require(member.size == size, "archive member size mismatch")
                stream = archive.extractfile(member)
                require(stream is not None, "missing archive member data")
                with stream:
                    payload = stream.read(size + 1)
                require(len(payload) == size and sha(payload) == digest, "archive member digest mismatch")
                observed.add(name)
                total += size
    except (tarfile.TarError, OSError, ValueError) as error:
        raise AdmissionError("invalid source tar") from error
    require(observed == set(expected), "missing archive member")
    return {"file_count": len(observed), "content_bytes": total}


def expanded_tar(path, source):
    checked_source(source)
    # The staged raw bytes were already checked before this decompression; do
    # not ask zstd to trust its frame's advertised output size or memory usage.
    data = run_bounded(["zstd", "--decompress", "--stdout", "--memory=64MB", str(path)],
                       source.tar_size, seconds=30)
    require(len(data) == source.tar_size and sha(data) == source.tar_sha256, "expanded tar digest/size mismatch")
    return data


def verify_archive(path, source):
    return inspect_tar(expanded_tar(path, source), source.members)


# This legacy material is authorized by the measured immutable platform parent,
# not by HTTP's mutable release metadata. Neither tuple may be overridden.
_BASIC_CLI_MAIN_SHA256 = "fd7a4e01077a92ef33276f29f583bf77158e000b8a872b4674d60ae7b2561b27"
_HTTP_EDGE = b'http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",'
_BASIC_CLI_PACKAGES_BLOCK = b'\tpackages {\n\t\t# HTTP data types (Method, Request, Response) come from the shared\n\t\t# roc-lang/http package so apps and other packages using it see the same\n\t\t# nominal types. The platform supplies only the effectful `Http.send!`.\n\t\thttp: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",\n\t}'


def check_legacy_parent_header(main):
    require(sha(main) == _BASIC_CLI_MAIN_SHA256, "legacy input parent member digest mismatch")
    require(main.count(b"\tpackages {\n") == 1
            and main.count(_BASIC_CLI_PACKAGES_BLOCK) == 1 and main.count(_HTTP_EDGE) == 1,
            "legacy input requires the exact sole admitted parent edge")


def verify_legacy_parent(raw_directory):
    parent = SOURCES["basic-cli"]
    # Revalidate RAW bytes and full inventory each time. A previously restored
    # source tree, sidecar, receipt or mutable upstream metadata cannot authorize
    # the legacy child. prepare(parent) has no legacy role and cannot recurse.
    archive = prepare(parent, raw_directory)
    raw = verified_raw(archive, parent)
    with tempfile.TemporaryDirectory(prefix=".parent-edge-", dir=raw_directory) as temporary:
        staged = Path(temporary) / parent.archive_name
        with staged.open("xb") as stream:
            os.chmod(staged, 0o600)
            stream.write(raw)
        data = expanded_tar(staged, parent)
        inspect_tar(data, parent.members)
        main_size = next(size for name, size, _ in parent.members if name == "main.roc")
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:") as contents:
            with contents.extractfile("main.roc") as stream:
                main = stream.read(main_size + 1)
        check_legacy_parent_header(main)
    return {"source": parent.key, "sha256": parent.sha256,
            "main_sha256": _BASIC_CLI_MAIN_SHA256, "edge": _HTTP_EDGE.decode()}


def cache_root(explicit=None, environment=None):
    environment = os.environ if environment is None else environment
    if explicit is not None:
        selected = explicit
    elif "XDG_CACHE_HOME" in environment:
        selected = environment["XDG_CACHE_HOME"]
        require(bool(selected), "XDG_CACHE_HOME is empty")
    else:
        require(bool(environment.get("HOME")), "HOME is required without XDG_CACHE_HOME")
        selected = str(Path(environment["HOME"]) / ".cache")
    root = Path(selected)
    require(root.is_absolute() and ".." not in root.parts, "cache root must be absolute")
    return root


def compiler_identity(environment=None):
    environment = os.environ if environment is None else environment
    selected = environment.get("RA_COMPILER")
    if selected is None:
        selected = shutil.which("roc", path=environment.get("PATH"))
    require(bool(selected), "trusted Roc compiler is unavailable")
    path = Path(selected).resolve(strict=True)
    require(path.is_file() and os.access(path, os.X_OK), "compiler must be an executable file")
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    version = run_bounded([str(path), "version"], 4096, seconds=30, environment=environment).decode().strip()
    require(bool(version), "compiler version is empty")
    return {"path": str(path), "sha256": digest.hexdigest(), "version": version}


def verify_tree(root, members):
    expected = {name: (size, digest) for name, size, digest in members}
    directories = {""}
    for name in expected:
        parent = PurePosixPath(name).parent
        while str(parent) != ".":
            directories.add(str(parent))
            parent = parent.parent
    require(stat.S_ISDIR(root.lstat().st_mode) and stat.S_IMODE(root.lstat().st_mode) == 0o700,
            "extracted root is unsafe")
    observed = set()
    observed_directories = {""}
    for directory, child_directories, files in os.walk(root, followlinks=False):
        for name in child_directories:
            path = Path(directory) / name
            relative = path.relative_to(root).as_posix()
            info = path.lstat()
            require(stat.S_ISDIR(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o700
                    and relative in directories, "unsafe or unexpected extracted directory")
            observed_directories.add(relative)
        for name in files:
            path = Path(directory) / name
            relative = path.relative_to(root).as_posix()
            info = path.lstat()
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and stat.S_IMODE(info.st_mode) == 0o600,
                    "unsafe extracted file type or mode")
            require(relative in expected and relative not in observed, "unexpected extracted file")
            size, digest = expected[relative]
            require(info.st_size == size, "extracted file size mismatch")
            with path.open("rb") as stream:
                data = stream.read(size + 1)
            require(len(data) == size and sha(data) == digest, "extracted file digest mismatch")
            observed.add(relative)
    require(observed == set(expected) and observed_directories == directories, "incomplete extracted tree")


def seed(source, raw_directory=None, explicit_cache_root=None):
    checked_source(source)
    packages = safe_directory(cache_root(explicit_cache_root) / "roc" / "packages")
    destination = packages / source.content_hash
    sidecar = packages / (source.content_hash + ".deps")
    absent(destination)
    absent(sidecar)
    compiler = compiler_identity()
    with tempfile.TemporaryDirectory(prefix=".source-admission-", dir=packages) as temporary:
        stage = Path(temporary)
        if raw_directory is None:
            raw_directory = os.environ.get("GRAPH_RELEASE_SOURCES_DIR")
        if raw_directory is None:
            raw_directory = stage / "raw"
        raw_path = prepare(source, raw_directory)
        raw = verified_raw(raw_path, source)  # Revalidate bytes on EVERY use.
        archive = stage / source.archive_name
        with archive.open("xb") as stream:
            os.chmod(archive, 0o600)
            stream.write(raw)
        inventory = verify_archive(archive, source)
        run_bounded([compiler["path"], "unbundle", source.archive_name], 8192,
                    seconds=60, cwd=stage)
        tree = stage / source.content_hash
        # The CLI creates its top-level output using the caller umask. Tighten
        # that one directory only; files/implicit directories must already have
        # the official unbundler's private modes, verified below.
        require(stat.S_ISDIR(tree.lstat().st_mode), "unbundler output is not a directory")
        tree.chmod(0o700)
        permitted = {source.archive_name, source.content_hash}
        if Path(raw_directory) == stage / "raw":
            permitted.add("raw")
        require({entry.name for entry in stage.iterdir()} == permitted, "unexpected unbundler output or sidecar")
        verify_tree(tree, source.members)
        absent(destination)
        absent(sidecar)
        atomic_insert(tree, destination)
    return {"source": source.key, "asset_id": source.asset_id, "sha256": source.sha256,
            "repository": source.repository, "tag": source.tag, "canonical_url": source.canonical_url,
            "published_asset_name": source.archive_name,
            "size": source.size, "content_hash": source.content_hash, "tar_bytes": source.tar_size,
            **inventory, "compiler": compiler, "package_directory": str(destination),
            "sidecar_created": False, "authorization": source.role,
            "upstream_release_immutable": source.role != "legacy-transitive",
            **({"parent_source": "basic-cli", "parent_main_sha256": _BASIC_CLI_MAIN_SHA256,
                "parent_edge_revalidated": True} if source.role == "legacy-transitive" else {})}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("prepare", "seed"))
    parser.add_argument("--source", choices=tuple(SOURCES), action="append", required=True)
    parser.add_argument("--raw-dir", type=Path)
    parser.add_argument("--cache-root", type=Path, help="explicit fresh XDG root (seed only)")
    args = parser.parse_args(argv)
    require(len(set(args.source)) == len(args.source), "duplicate source selection")
    raw_directory = args.raw_dir or os.environ.get("GRAPH_RELEASE_SOURCES_DIR")
    if args.operation == "prepare":
        require(args.cache_root is None and raw_directory is not None, "prepare requires --raw-dir and no --cache-root")
        receipts = [{"source": name, "archive": str(prepare(SOURCES[name], raw_directory)),
                     "sha256": SOURCES[name].sha256, "size": SOURCES[name].size,
                     "asset_id": SOURCES[name].asset_id, "canonical_url": SOURCES[name].canonical_url,
                     "published_asset_name": SOURCES[name].archive_name} for name in args.source]
    elif raw_directory is None:
        # Share only raw bytes within this invocation. Each source admission
        # still rehashes and freshly unbundles into its own private cache stage.
        with tempfile.TemporaryDirectory(prefix="graph-release-sources-") as temporary:
            receipts = [seed(SOURCES[name], Path(temporary), args.cache_root) for name in args.source]
    else:
        receipts = [seed(SOURCES[name], raw_directory, args.cache_root) for name in args.source]
    print(json.dumps({"admitted_sources": receipts}, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except AdmissionError as error:
        print(f"source admission failed: {error}", file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, UnicodeError):
        # OS exceptions may include caller paths or external data. Report the
        # refusal without reflecting those strings into CI logs.
        print("source admission failed: unsafe or unavailable input", file=sys.stderr)
        sys.exit(1)

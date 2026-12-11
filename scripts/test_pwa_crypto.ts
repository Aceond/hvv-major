// 对照验证 pwaCrypto.ts 的 md5/sha1/签名算法（node 直接运行 .ts）
import { md5, sha1, buildSignedPwaParams } from '../src/lib/pwaCrypto.ts'

let failed = 0
function eq(label: string, got: string, want: string) {
  const ok = got === want
  if (!ok) failed++
  console.log(`${ok ? 'PASS' : 'FAIL'} ${label}: ${ok ? got : `got=${got} want=${want}`}`)
}

// MD5 已知向量
eq('md5("")', md5(''), 'd41d8cd98f00b204e9800998ecf8427e')
eq('md5("abc")', md5('abc'), '900150983cd24fb0d6963f7d28e17f72')
eq('md5("The quick brown fox jumps over the lazy dog")', md5('The quick brown fox jumps over the lazy dog'), '9e107d9d372bb6826bd81d3542a419d6')
eq('md5(1234567890 x 8)', md5('12345678901234567890123456789012345678901234567890123456789012345678901234567890'), '57edf4a22be3c955ac49da2e2107b67a')

// SHA-1 已知向量
eq('sha1("")', sha1(''), 'da39a3ee5e6b4b0d3255bfef95601890afd80709')
eq('sha1("abc")', sha1('abc'), 'a9993e364706816aba3e25717850c26c9cd0d89d')
eq('sha1("The quick brown fox jumps over the lazy dog")', sha1('The quick brown fox jumps over the lazy dog'), '2fd4e1c67a2d28fced849ee1bb76e7391b93eb12')

// 完整签名：固定 randnum/ts 复现 python pure_sign（脚本内不可注入随机，这里直接按算法复算）
const data = 'access_token=abc&match_id=123'
const randnum = '123456'
const ts = '1700000000'
const prefix = md5(randnum + ts + data)
const sign = sha1('20000' + prefix + '969c1bcfdc527c319157cc48f83b1d106ebdeca3e8d9763f1ae6b88dde9b3ea9')
console.log(`\n签名复算(固定rand/ts): a=20000 r=${randnum} s=${sign} t=${ts}`)
// 用 python 对照：python -c "import hashlib; data='access_token=abc&match_id=123'; r='123456'; t='1700000000'; p=hashlib.md5((r+t+data).encode()).hexdigest(); print(hashlib.sha1(('20000'+p+'969c1bcfdc527c319157cc48f83b1d106ebdeca3e8d9763f1ae6b88dde9b3ea9').encode()).hexdigest())"

// buildSignedPwaParams 结构检查
const params = buildSignedPwaParams({ access_token: 'abc', match_id: '123', size: 5 })
const keys = Object.keys(params).sort().join(',')
eq('buildSignedPwaParams keys', keys, 'a,access_token,match_id,r,s,size,t')

console.log(failed === 0 ? '\nALL PASS' : `\n${failed} FAILED`)
process.exit(failed === 0 ? 0 : 1)

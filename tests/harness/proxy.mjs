import http from 'http';import crypto from 'crypto';
const SECRET='taqvion-test-secret-0123456789abcdef0123';
http.createServer((rq,rs)=>{const u=rq.url;
 if(u.startsWith('/auth/v1/user')){const t=(rq.headers.authorization||'').replace('Bearer ','').split('.');if(t.length!==3||crypto.createHmac('sha256',SECRET).update(t[0]+'.'+t[1]).digest('base64url')!==t[2]){rs.writeHead(401,{'content-type':'application/json'});return rs.end('{"msg":"bad jwt"}')}const sub=JSON.parse(Buffer.from(t[1],'base64url')).sub;rs.writeHead(200,{'content-type':'application/json'});return rs.end(JSON.stringify({id:sub,aud:'authenticated',role:'authenticated'}))}
 const p=http.request({host:'127.0.0.1',port:3000,path:u.replace('/rest/v1',''),method:rq.method,headers:rq.headers},r=>{rs.writeHead(r.statusCode,r.headers);r.pipe(rs)});p.on('error',()=>{rs.writeHead(502);rs.end()});rq.pipe(p)}).listen(3100);

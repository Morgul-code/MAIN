import hashlib, json, pathlib, tempfile, unittest
from verify_local_model import verify

class WrappedLocalModel(unittest.TestCase):
    def test_raw_wrapped_and_corruption(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root/"blobs").mkdir()
            def put(content):
                digest=hashlib.sha256(content).hexdigest()
                (root/"blobs"/("sha256-"+digest)).write_bytes(content)
                return {"digest":"sha256:"+digest,"size":len(content)}
            config=put(b"{}")
            model=put(b"synthetic model")
            original=json.dumps({"config":config,"layers":[model]}).encode()
            pin=hashlib.sha256(original).hexdigest()
            manifest=root/"manifest"
            manifest.write_bytes(original)
            self.assertTrue(verify(root,manifest,pin))
            nested=put(original)
            manifest.write_bytes(json.dumps({"config":config,"layers":[model,nested]}).encode())
            self.assertTrue(verify(root,manifest,pin))
            self.assertFalse(verify(root,manifest,"0"*64))
            (root/"blobs"/("sha256-"+model["digest"][7:])).write_bytes(b"broken")
            self.assertFalse(verify(root,manifest,pin))

if __name__ == "__main__":
    unittest.main()

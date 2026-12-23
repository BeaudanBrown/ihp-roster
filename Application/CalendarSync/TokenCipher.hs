{-# LANGUAGE PackageImports #-}

-- | Authenticated encryption for calendar credentials. Each ciphertext is bound
-- to its owner, so it cannot be moved to another person's row.
module Application.CalendarSync.TokenCipher
    ( decryptCalendarSecret
    , encryptCalendarSecret
    ) where

import Application.Error.Runtime (ExternalRuntimeCategory (..),
                                  throwExternalRuntimeMessage)
import Control.Monad (guard)
import qualified "crypton" Crypto.Cipher.AES as AES
import qualified "crypton" Crypto.Cipher.Types as Cipher
import qualified "crypton" Crypto.Error as Crypto
import qualified "crypton" Crypto.Hash as Hash
import qualified "crypton" Crypto.MAC.HMAC as HMAC
import qualified "crypton" Crypto.Random as Random
import qualified Data.ByteArray as ByteArray
import qualified Data.ByteString as ByteString
import qualified Data.ByteString.Base64 as Base64
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import qualified Data.UUID as UUID
import Generated.Types
import IHP.ModelSupport (unpackId)
import IHP.Prelude

encryptCalendarSecret :: Text -> Id User -> Text -> IO Text
encryptCalendarSecret key ownerId plaintext = do
    nonce :: ByteString <- Random.getRandomBytes 12
    case calendarAead key nonce of
        Nothing -> throwExternalRuntimeMessage ProviderRuntimeInvariant "Calendar credential encryption is unavailable"
        Just aead -> do
            let (authTag, ciphertext) = Cipher.aeadSimpleEncrypt aead (ownerContext ownerId) (TextEncoding.encodeUtf8 plaintext) authTagLength
            pure (Text.intercalate ":" (cipherVersion : map encode [nonce, ciphertext, ByteArray.convert (Cipher.unAuthTag authTag)]))
  where
    encode = TextEncoding.decodeUtf8 . Base64.encode

-- | 'Nothing' when the value was altered, belongs to someone else, or was
-- encrypted with a different key.
decryptCalendarSecret :: Text -> Id User -> Text -> Maybe Text
decryptCalendarSecret key ownerId encrypted =
    case Text.splitOn ":" encrypted of
        [version, encodedNonce, encodedCiphertext, encodedAuthTag] -> do
            guard (version == cipherVersion)
            nonce <- decode encodedNonce
            ciphertext <- decode encodedCiphertext
            authTag <- decode encodedAuthTag
            -- A shortened tag would be cheaper to forge.
            guard (ByteString.length authTag == authTagLength)
            aead <- calendarAead key nonce
            plaintext <- Cipher.aeadSimpleDecrypt aead (ownerContext ownerId) ciphertext (Cipher.AuthTag (ByteArray.convert authTag))
            rightToMaybe (TextEncoding.decodeUtf8' plaintext)
        _ -> Nothing
  where
    decode = rightToMaybe . Base64.decode . TextEncoding.encodeUtf8
    rightToMaybe :: Either failure value -> Maybe value
    rightToMaybe = either (const Nothing) Just

cipherVersion :: Text
cipherVersion = "v1"

authTagLength :: Int
authTagLength = 16

ownerContext :: Id User -> ByteString
ownerContext ownerId = "bepis-calendar-credential-v1:" <> UUID.toASCIIBytes (unpackId ownerId)

calendarAead :: Text -> ByteString -> Maybe (Cipher.AEAD AES.AES256)
calendarAead key nonce = do
    cipher <- Crypto.maybeCryptoError (Cipher.cipherInit derivedKey)
    Crypto.maybeCryptoError (Cipher.aeadInit Cipher.AEAD_GCM (cipher :: AES.AES256) nonce)
  where
    derivedKey :: ByteString
    derivedKey = ByteArray.convert (HMAC.hmac (TextEncoding.encodeUtf8 key) ("bepis-calendar-credential-key-v1" :: ByteString) :: HMAC.HMAC Hash.SHA256)

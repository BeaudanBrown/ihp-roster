{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeApplications #-}

-- | The local (executable) fragment descriptor. Never part of a subscription
-- or notification: only the semantic fragment key travels on that transport.
module Application.Helper.FrontendContract.Surface.MountedFragment
    ( Fields, FragmentKey, TargetId, Url, Protection, fields
    ) where

import Application.Helper.FrontendContract.Core (FieldIR)
import Application.Helper.FrontendContract.Reflect.Core (reflectFieldList)
import Application.Helper.FrontendContract.Surface.DSL (Field, WireType (..))
import Application.Helper.FrontendContract.Surface.Live (SurfaceFragmentKey)
import Application.Helper.FrontendContract.Surface.Reflect ()

data FragmentKey
data TargetId
data Url
data Protection
data FrontendSurfaceFragmentProtection

type Fields =
    '[ Field FragmentKey ('WireRef SurfaceFragmentKey)
     , Field TargetId 'WireText
     , Field Url 'WireText
     , Field Protection ('WireRef FrontendSurfaceFragmentProtection)
     ]

fields :: [FieldIR]
fields = reflectFieldList @_ @Fields
